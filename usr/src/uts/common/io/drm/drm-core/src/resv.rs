// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

//! Reservation objects: the fences of the work that uses a buffer (Linux's
//! `dma_resv`).
//!
//! Every GEM object has a [`Resv`]. Work that reads or writes the buffer
//! adds its fence with a [`Usage`]: `Kernel` for memory management the
//! kernel itself does (moves, clears), `Write` for work that writes the
//! buffer (the "exclusive" fence of older kernels), `Read` for readers
//! (the "shared" fences) and `Bookkeep` for fences that only keep the
//! buffer alive. Usages are ordered, and asking for a usage covers every
//! more important one: waiting with `Read` (before writing the buffer)
//! waits for kernel, write and read fences, waiting with `Write` (before
//! reading it) for kernel and write fences.
//!
//! Adding fences requires the reservation's [`WwMutex`] held (the guard is
//! the proof, and a guard of another object is refused with `EINVAL`), so
//! that a job can lock all its buffers with a transaction
//! ([`crate::wwmutex::lock_all`]), check their fences and add its own
//! atomically. Readers (tests, waits, snapshots) take a short internal
//! mutex instead and iterate with it held: there is no RCU, and a waiter
//! copies the fences it needs before it sleeps. Adding a fence replaces a
//! signalled one and an older fence of the same context with a usage that
//! is not more important, as Linux does, so the list stays as long as the
//! number of timelines using the buffer.
//!
//! A reservation knows no fence domain and publishes none itself, while it
//! may hold fences of any domain (the core module's, for a C driver's
//! fences, or another device's), and it cannot rely on its callers to
//! publish the domain of a fence it releases: the dma-buf sync ioctl
//! publishes only its own device's domain, and a driver publishes the
//! module's only in passing (a later `dma_fence_put`). So every reference
//! it lets go of, a replaced fence, a refused one, a waiter's copy or a
//! cleared one, is dropped with [`Fence::put_parked`]: a last reference
//! is parked on the fence's own domain, whose drain destroys it and
//! publishes, as the implicit drop of a GEM object's reservation does.

use ddi::{Errno, Sleepable};

use crate::fence::{Fence, FenceDomain};
use crate::karc::KArc;
use crate::ksync::{KMutex, Nanos};
use crate::kvec::KVec;
use crate::wwmutex::{RESERVATION_CLASS, WwGuard, WwMutex};

/// What a fence in a reservation stands for; ordered from most to least
/// important.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Usage {
    /// Kernel memory management.
    Kernel,
    /// Work writing the buffer.
    Write,
    /// Work reading the buffer.
    Read,
    /// Fences that only keep the buffer alive.
    Bookkeep,
}

/// A reservation object. See the module documentation.
pub struct Resv {
    lock: WwMutex<()>,
    fences: KMutex<KVec<(Fence, Usage)>>,
}

impl Resv {
    /// An empty reservation.
    pub fn new() -> Resv {
        Resv { lock: WwMutex::new((), &RESERVATION_CLASS), fences: KMutex::new(KVec::new()) }
    }

    /// The mutex that serialises changes, for [`crate::wwmutex::lock_all`]
    /// and [`WwMutex::lock_plain`].
    pub fn lock(&self) -> &WwMutex<()> {
        &self.lock
    }

    /// Adds `fence` with `usage`; the caller holds the reservation's
    /// mutex (`guard`). A signalled fence, and a fence of the same context
    /// that `fence` supersedes (not later, usage not more important), are
    /// replaced; the replaced reference, and `fence` itself if it is
    /// refused, are parked on their own domains ([`Fence::put_parked`]).
    pub fn add_fence(&self, guard: &WwGuard<'_, ()>, fence: Fence, usage: Usage, ctx: &Sleepable) -> Result<(), Errno> {
        if !self.lock.owns(guard) {
            fence.put_parked();
            return Err(Errno::EINVAL);
        }
        self.add_locked(fence, usage, ctx)
    }

    /// [`Resv::add_fence`] for a lock taken with
    /// [`WwMutex::lock_raw`](crate::wwmutex::WwMutex::lock_raw) (the
    /// facade's `dma_resv_add_fence`): `EINVAL` unless the calling thread
    /// holds the lock that way.
    pub fn add_fence_raw(&self, fence: Fence, usage: Usage, ctx: &Sleepable) -> Result<(), Errno> {
        if !self.lock.held_raw_by_current() {
            fence.put_parked();
            return Err(Errno::EINVAL);
        }
        self.add_locked(fence, usage, ctx)
    }

    /// Makes room for `n` more fences (`dma_resv_reserve_fences`).
    pub fn reserve(&self, n: usize, ctx: &Sleepable) -> Result<(), Errno> {
        self.fences.lock().reserve(n, ctx)
    }

    fn add_locked(&self, fence: Fence, usage: Usage, ctx: &Sleepable) -> Result<(), Errno> {
        let mut l = self.fences.lock();
        let slot = l.iter().position(|(old, u)| {
            old.is_signaled() || (old.context() == fence.context() && !old.is_later(&fence) && *u >= usage)
        });
        let old = match slot.and_then(|i| l.get_mut(i)) {
            Some(e) => Some(core::mem::replace(e, (fence, usage)).0),
            None => {
                l.push((fence, usage), ctx)?;
                None
            }
        };
        drop(l);
        if let Some(o) = old {
            o.put_parked();
        }
        Ok(())
    }

    /// Returns references to the unsignalled fences with a usage at least
    /// as important as `usage`, as a snapshot.
    pub fn fences(&self, usage: Usage, ctx: &Sleepable) -> Result<KVec<Fence>, Errno> {
        let mut out = KVec::new();
        let l = self.fences.lock();
        for (f, u) in l.iter() {
            if *u <= usage && !f.is_signaled() {
                out.push(f.clone(), ctx)?;
            }
        }
        Ok(out)
    }

    /// Returns references to the fences with a usage at least as important
    /// as `usage`, each with its own usage, as a snapshot; signalled ones
    /// too if `signaled` (a holder of the lock sees every fence, as Linux's
    /// locked iteration does, including errors of signalled ones).
    pub fn entries(&self, usage: Usage, signaled: bool, ctx: &Sleepable) -> Result<KVec<(Fence, Usage)>, Errno> {
        let mut out = KVec::new();
        let l = self.fences.lock();
        for (f, u) in l.iter() {
            if *u <= usage && (signaled || !f.is_signaled()) {
                out.push((f.clone(), *u), ctx)?;
            }
        }
        Ok(out)
    }

    /// Reports whether every fence with a usage at least as important as
    /// `usage` has signalled.
    pub fn test_signaled(&self, usage: Usage) -> bool {
        self.fences.lock().iter().all(|(f, u)| *u > usage || f.is_signaled())
    }

    /// Waits for every fence with a usage at least as important as
    /// `usage`, as [`Fence::wait`] does (`ETIME`, `EINTR`).
    pub fn wait(&self, usage: Usage, intr: bool, deadline: Option<Nanos>, ctx: &Sleepable) -> Result<(), Errno> {
        let fs = self.fences(usage, ctx)?;
        let mut r = Ok(());
        for f in fs.iter() {
            if r.is_ok() {
                r = f.wait(intr, deadline, ctx);
            }
        }
        for f in drain(fs) {
            f.put_parked();
        }
        r
    }

    /// Returns one fence that signals when all fences with a usage at least
    /// as important as `usage` have: `None` if there is none left, the
    /// fence itself if there is one, otherwise an array on a new context
    /// (Linux's `dma_resv_get_singleton`).
    pub fn singleton(&self, domain: &KArc<FenceDomain>, usage: Usage, ctx: &Sleepable) -> Result<Option<Fence>, Errno> {
        let mut fs = self.fences(usage, ctx)?;
        match fs.len() {
            0 => Ok(None),
            1 => Ok(fs.swap_remove(0)),
            _ => Fence::array(domain, fs, domain.alloc_contexts(1), 1, false, ctx).map(Some),
        }
    }

    /// Drops every fence, for a reservation being destroyed (thread
    /// context); last references are parked on their own domains.
    pub fn clear(&self, _ctx: &Sleepable) {
        let l = core::mem::take(&mut *self.fences.lock());
        for (f, _) in drain_pairs(l) {
            f.put_parked();
        }
    }

    /// Returns the number of fences held, signalled ones included.
    pub fn len(&self) -> usize {
        self.fences.lock().len()
    }

    /// Reports whether no fence is held.
    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// Moves every fence (with its usage) to `to`, after the ones `to`
    /// holds; this reservation is empty afterwards. Allocates nothing when
    /// `to` is empty. For a reservation that must outlive its owner (a GEM
    /// object's, which the driver still uses after the core's object went).
    pub fn move_fences_to(&self, to: &Resv, ctx: &Sleepable) {
        let moved = core::mem::take(&mut *self.fences.lock());
        let mut l = to.fences.lock();
        if l.is_empty() {
            *l = moved;
            return;
        }
        drop(l);
        for (f, u) in drain_pairs(moved) {
            // Nobody else can reach `to` yet (its owner is about to get
            // it): no lock to take. Without memory for the entry the fence
            // cannot be waited for any more, as when its owner is gone.
            let _ = to.add_locked(f, u, ctx);
        }
    }
}

impl Default for Resv {
    fn default() -> Self {
        Self::new()
    }
}

fn drain(mut v: KVec<Fence>) -> impl Iterator<Item = Fence> {
    core::iter::from_fn(move || v.swap_remove(v.len().wrapping_sub(1)))
}

fn drain_pairs(mut v: KVec<(Fence, Usage)>) -> impl Iterator<Item = (Fence, Usage)> {
    core::iter::from_fn(move || v.swap_remove(v.len().wrapping_sub(1)))
}

#[cfg(test)]
mod tests {
    extern crate std;
    use super::*;
    use crate::defer::Ctx;
    use crate::wwmutex::{WwAcquireCtx, lock_all};
    use core::sync::atomic::Ordering;
    use std::sync::Arc;
    use std::thread;
    use std::vec::Vec;

    fn sleep() -> Sleepable {
        // SAFETY: host test threads may block.
        unsafe { Sleepable::assume() }
    }

    #[test]
    fn usages_replacement_and_waits() {
        let ctx = sleep();
        let d = FenceDomain::new_test(&ctx);
        let r = Resv::new();
        let other = Resv::new();
        let (c1, c2) = (d.alloc_contexts(1), d.alloc_contexts(1));
        let w1 = Fence::new(&d, c1, 1, &ctx).unwrap();
        let r1 = Fence::new(&d, c2, 1, &ctx).unwrap();
        {
            let g = r.lock().lock_plain(&ctx);
            let og = other.lock().lock_plain(&ctx);
            assert_eq!(r.add_fence(&og, w1.clone(), Usage::Write, &ctx), Err(Errno::EINVAL), "another object's guard");
            r.add_fence(&g, w1.clone(), Usage::Write, &ctx).unwrap();
            r.add_fence(&g, r1.clone(), Usage::Read, &ctx).unwrap();
            // A later fence of the same context and usage replaces w1.
            let w2 = Fence::new(&d, c1, 2, &ctx).unwrap();
            r.add_fence(&g, w2.clone(), Usage::Write, &ctx).unwrap();
            assert_eq!(r.len(), 2);
            w2.signal(Ctx::Sleep(&ctx));
            drop(w2);
        }
        assert!(r.test_signaled(Usage::Write), "the write fence signalled");
        assert!(!r.test_signaled(Usage::Read), "the reader has not");
        assert_eq!(r.wait(Usage::Read, true, Some(crate::ksync::now() + 10_000_000), &ctx), Err(crate::ksync::ETIME));
        let one = r.singleton(&d, Usage::Read, &ctx).unwrap().unwrap();
        assert!(Fence::ptr_eq(&one, &r1));
        {
            let g = r.lock().lock_plain(&ctx);
            let r2 = Fence::new(&d, d.alloc_contexts(1), 1, &ctx).unwrap();
            r.add_fence(&g, r2.clone(), Usage::Read, &ctx).unwrap();
            let both = r.singleton(&d, Usage::Bookkeep, &ctx).unwrap().unwrap();
            assert_eq!(both.array_members().map(<[Fence]>::len), Some(2));
            r1.signal(Ctx::Sleep(&ctx));
            assert!(!both.is_signaled());
            r2.signal(Ctx::Sleep(&ctx));
            assert!(both.is_signaled());
            drop((both, r2));
        }
        assert_eq!(r.wait(Usage::Bookkeep, true, None, &ctx), Ok(()));
        assert!(r.singleton(&d, Usage::Read, &ctx).unwrap().is_none());
        r.clear(&ctx);
        drop((one, w1, r1));
        d.drain(&ctx);
        assert_eq!(d.stats.live(), [0; 8]);
    }

    /// A GEM object's fences move to the reservation that outlives it
    /// (the facade's release order): waits on the new one see them, the old
    /// one is empty, and a second move appends.
    #[test]
    fn move_fences_to_a_fresh_reservation() {
        let ctx = sleep();
        let d = FenceDomain::new_test(&ctx);
        let old = Resv::new();
        let new = Resv::new();
        let (c1, c2) = (d.alloc_contexts(1), d.alloc_contexts(1));
        let w = Fence::new(&d, c1, 1, &ctx).unwrap();
        let b = Fence::new(&d, c2, 1, &ctx).unwrap();
        {
            let g = old.lock().lock_plain(&ctx);
            old.add_fence(&g, w.clone(), Usage::Write, &ctx).unwrap();
            old.add_fence(&g, b.clone(), Usage::Bookkeep, &ctx).unwrap();
        }
        old.move_fences_to(&new, &ctx);
        assert!(old.is_empty(), "the old reservation gave everything up");
        assert_eq!(new.len(), 2);
        assert!(!new.test_signaled(Usage::Write));
        w.signal(Ctx::Sleep(&ctx));
        assert!(new.test_signaled(Usage::Write));
        assert!(!new.test_signaled(Usage::Bookkeep), "the bookkeeping fence came along");
        // A second move appends (and replaces the signalled write fence).
        let third = Resv::new();
        let x = Fence::new(&d, d.alloc_contexts(1), 1, &ctx).unwrap();
        {
            let g = third.lock().lock_plain(&ctx);
            third.add_fence(&g, x.clone(), Usage::Read, &ctx).unwrap();
        }
        third.move_fences_to(&new, &ctx);
        assert!(third.is_empty());
        assert_eq!(new.len(), 2, "x took the signalled entry's slot");
        b.signal(Ctx::Sleep(&ctx));
        x.signal(Ctx::Sleep(&ctx));
        assert_eq!(new.wait(Usage::Bookkeep, true, None, &ctx), Ok(()));
        new.clear(&ctx);
        drop((w, b, x));
        d.drain(&ctx);
        assert_eq!(d.stats.live(), [0; 8]);
    }

    /// Jobs on eight threads lock the reservations of random buffer sets in
    /// random orders, wait for their fences, add their own and signal it
    /// later: every job sees the previous writer of each of its buffers
    /// signalled before it adds its own write fence.
    #[test]
    fn concurrent_jobs_serialise_through_reservations() {
        let ctx = sleep();
        let d = FenceDomain::new_test(&ctx);
        let bufs: Arc<Vec<Resv>> = Arc::new((0..5).map(|_| Resv::new()).collect());
        let hs: Vec<_> = (0..8u64)
            .map(|t| {
                let (bufs, d) = (bufs.clone(), d.clone());
                thread::spawn(move || {
                    let ctx = sleep();
                    let context = d.alloc_contexts(1);
                    let mut seed = t + 11;
                    for n in 1..=100u64 {
                        seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
                        let pick: Vec<&WwMutex<()>> =
                            (0..5).filter(|i| (seed >> (30 + i)) & 1 == 1).map(|i| bufs[i].lock()).collect();
                        let tx = WwAcquireCtx::new(&RESERVATION_CLASS);
                        let (gs, _) = lock_all(&pick, &tx, false, &ctx).unwrap();
                        let job = Fence::new(&d, context, n, &ctx).unwrap();
                        for g in gs.iter() {
                            // lock_all returns the guards in its own order.
                            let b = bufs.iter().find(|b| b.lock().owns(g)).unwrap();
                            b.wait(Usage::Read, false, None, &ctx).unwrap();
                            assert!(b.test_signaled(Usage::Read));
                            b.add_fence(g, job.clone(), Usage::Write, &ctx).unwrap();
                        }
                        drop(gs);
                        thread::yield_now();
                        job.signal(Ctx::Sleep(&ctx));
                        job.put(Ctx::Sleep(&ctx));
                    }
                })
            })
            .collect();
        for h in hs {
            h.join().unwrap();
        }
        for b in bufs.iter() {
            assert!(b.test_signaled(Usage::Bookkeep));
            b.clear(&ctx);
        }
        drop(bufs);
        d.drain(&ctx);
        assert_eq!(d.stats.live(), [0; 8]);
    }

    fn deferred(d: &FenceDomain) -> u64 {
        d.stats.deferred.load(Ordering::SeqCst)
    }

    /// Drains `d` and checks that nothing of it is left.
    fn finish(d: KArc<FenceDomain>) {
        d.drain(&sleep());
        assert_eq!(d.stats.live(), [0; 8], "every fence is gone");
        assert_eq!(d.published_live(), [0; 8], "and published as gone");
        assert_eq!(KArc::strong_count(&d), 1);
    }

    /// Checks that `d` parked one fence since `d0` without destroying it,
    /// so its published copy still equals its live counters, then that
    /// its drain destroys the fence and publishes once more than `p0`.
    fn parked_then_drained(d: &FenceDomain, p0: u64, d0: u64, live: u64) {
        assert_eq!(d.published_live(), d.stats.live(), "the published copy is not stale");
        assert_eq!(d.stats.live()[0], live, "parked, not destroyed in passing");
        assert_eq!(deferred(d), d0 + 1, "one fence parked");
        d.drain(&sleep());
        assert_eq!(d.stats.live()[0], live - 1, "the drain destroyed it");
        assert_eq!(d.published_live(), d.stats.live(), "and published");
        assert_eq!(d.publishes(), p0 + 1);
    }

    /// A signalled fence of another domain whose last reference the
    /// reservation holds is replaced by a fence of the reservation's
    /// user: it is parked on its own domain, whose drain destroys and
    /// publishes it, rather than destroyed with that domain unpublished.
    #[test]
    fn a_replaced_fence_of_another_domain_is_parked() {
        let ctx = sleep();
        let a = FenceDomain::new_test(&ctx);
        let b = FenceDomain::new_test(&ctx);
        let r = Resv::new();
        let fb = Fence::new(&b, b.alloc_contexts(1), 1, &ctx).unwrap();
        fb.signal(Ctx::Sleep(&ctx));
        let fa = Fence::new(&a, a.alloc_contexts(1), 1, &ctx).unwrap();
        {
            let g = r.lock().lock_plain(&ctx);
            // The reservation takes the only reference to fb.
            r.add_fence(&g, fb, Usage::Write, &ctx).unwrap();
            b.publish();
            let (p0, d0) = (b.publishes(), deferred(&b));
            r.add_fence(&g, fa.clone(), Usage::Write, &ctx).unwrap();
            assert_eq!(r.len(), 1, "fb was replaced");
            parked_then_drained(&b, p0, d0, 1);
        }
        fa.signal(Ctx::Sleep(&ctx));
        fa.put(Ctx::Sleep(&ctx));
        r.clear(&ctx);
        finish(a);
        finish(b);
    }

    /// The same for a fence of the reservation user's own domain: the
    /// reservation publishes no domain, so it parks that fence too.
    #[test]
    fn a_replaced_fence_of_the_own_domain_is_parked() {
        let ctx = sleep();
        let a = FenceDomain::new_test(&ctx);
        let r = Resv::new();
        let context = a.alloc_contexts(1);
        let f1 = Fence::new(&a, context, 1, &ctx).unwrap();
        f1.signal(Ctx::Sleep(&ctx));
        let f2 = Fence::new(&a, context, 2, &ctx).unwrap();
        {
            let g = r.lock().lock_plain(&ctx);
            r.add_fence(&g, f1, Usage::Write, &ctx).unwrap();
            a.publish();
            let (p0, d0) = (a.publishes(), deferred(&a));
            r.add_fence(&g, f2.clone(), Usage::Write, &ctx).unwrap();
            assert_eq!(r.len(), 1, "f1 was replaced");
            // f1 parked, f2 held by the reservation and by us.
            parked_then_drained(&a, p0, d0, 2);
        }
        f2.signal(Ctx::Sleep(&ctx));
        f2.put(Ctx::Sleep(&ctx));
        r.clear(&ctx);
        finish(a);
    }

    /// A fence the reservation refuses (another object's guard, or no lock
    /// held for `add_fence_raw`) and whose only reference it was given is
    /// parked on its domain.
    #[test]
    fn a_refused_fence_is_parked() {
        let ctx = sleep();
        let b = FenceDomain::new_test(&ctx);
        let r = Resv::new();
        let other = Resv::new();
        let f1 = Fence::new(&b, b.alloc_contexts(1), 1, &ctx).unwrap();
        b.publish();
        let (p0, d0) = (b.publishes(), deferred(&b));
        {
            let og = other.lock().lock_plain(&ctx);
            assert_eq!(r.add_fence(&og, f1, Usage::Read, &ctx), Err(Errno::EINVAL));
        }
        parked_then_drained(&b, p0, d0, 1);
        let f2 = Fence::new(&b, b.alloc_contexts(1), 1, &ctx).unwrap();
        b.publish();
        let (p0, d0) = (b.publishes(), deferred(&b));
        assert_eq!(r.add_fence_raw(f2, Usage::Read, &ctx), Err(Errno::EINVAL), "not locked");
        parked_then_drained(&b, p0, d0, 1);
        assert!(r.is_empty());
        finish(b);
    }

    /// `clear` parks a fence of another domain whose last reference the
    /// reservation held.
    #[test]
    fn clear_parks_a_fence_of_another_domain() {
        let ctx = sleep();
        let b = FenceDomain::new_test(&ctx);
        let r = Resv::new();
        let fb = Fence::new(&b, b.alloc_contexts(1), 1, &ctx).unwrap();
        {
            let g = r.lock().lock_plain(&ctx);
            r.add_fence(&g, fb, Usage::Read, &ctx).unwrap();
        }
        b.publish();
        let (p0, d0) = (b.publishes(), deferred(&b));
        r.clear(&ctx);
        assert!(r.is_empty());
        parked_then_drained(&b, p0, d0, 1);
        finish(b);
    }
}
