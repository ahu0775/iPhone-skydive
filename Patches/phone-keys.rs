// Modified by f1owerain for iPhone-skydive. See CHANGELOG.md.
// Discrete Indigo taps do not require an attached hardware keyboard.
// A failed write may still have reached the device. Release every attempted
// key and modifier before reporting failure, and do not replay input.
pub(super) trait EdgeSink {
    type Error;
    async fn edge(&mut self, usage: u16, down: bool) -> Result<(), Self::Error>;
    async fn wait_ms(&mut self, millis: u64);
}

pub(super) async fn tap<S: EdgeSink>(
    sink: &mut S,
    key: u16,
    modifier: Option<u16>,
) -> Result<(), S::Error> {
    if let Some(m) = modifier {
        if let Err(error) = sink.edge(m, true).await {
            let _ = sink.edge(m, false).await;
            return Err(error);
        }
        // Indigo reports that each edge was enqueued, not when the app
        // consumed it. Separate Command, the main key and both releases.
        if m == 0xe3 { sink.wait_ms(24).await; }
    }
    let down = sink.edge(key, true).await;
    if down.is_ok() {
        // Let iOS see the press even when the paired transport is very fast.
        match modifier {
            Some(0xe3) => sink.wait_ms(32).await,
            Some(0xe1) => sink.wait_ms(12).await,
            None => sink.wait_ms(8).await,
            _ => {}
        }
    }
    let up = sink.edge(key, false).await;
    if modifier == Some(0xe3) && up.is_ok() { sink.wait_ms(16).await; }
    let released = if let Some(m) = modifier { sink.edge(m, false).await } else { Ok(()) };
    let result = down.and(up).and(released);
    if modifier == Some(0xe1) && result.is_ok() { sink.wait_ms(32).await; }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{future::Future, task::{Context, Poll, Waker}};

    #[derive(Default)]
    struct Sink { edges: Vec<(u16,bool)>, gaps: Vec<u64>, fail: usize }
    impl EdgeSink for Sink {
        type Error = usize;
        async fn edge(&mut self, usage: u16, down: bool) -> Result<(), usize> {
            self.edges.push((usage, down));
            if self.edges.len() == self.fail { Err(self.fail) } else { Ok(()) }
        }
        async fn wait_ms(&mut self, millis: u64) { self.gaps.push(millis); }
    }

    fn run(f: impl Future<Output = Result<(), usize>>) -> Result<(), usize> {
        match std::pin::pin!(f).poll(&mut Context::from_waker(Waker::noop())) {
            Poll::Ready(r) => r,
            Poll::Pending => panic!("mock cannot block"),
        }
    }

    #[test]
    fn repeated_taps_letters_arrows_and_form_keys() {
        let mut s = Sink::default();
        for key in (4..=0x38).chain(0x4f..=0x52) {
            s.edges.clear();
            for _ in 0..2 { run(tap(&mut s,key,None)).unwrap(); }
            assert_eq!(s.edges, [(key,true),(key,false),(key,true),(key,false)]);
        }
        assert!(s.gaps.iter().all(|&ms| ms == 8));
    }

    #[test]
    fn shift_tab_select_all_paste_and_repeated_digit() {
        for (key,m) in [(0x2b,0xe1),(0x04,0xe3),(0x19,0xe3),(0x25,0xe1)] {
            let mut s = Sink::default();
            run(tap(&mut s,key,Some(m))).unwrap();
            assert_eq!(s.edges, [(m,true),(key,true),(key,false),(m,false)]);
            if m == 0xe1 { assert_eq!(s.gaps,[12,32]); } else { assert_eq!(s.gaps,[24,32,16]); }
            run(tap(&mut s,key,None)).unwrap();
            assert_eq!(&s.edges[4..], [(key,true),(key,false)]);
        }
    }

    #[test]
    fn failure_releases_without_replay_or_ack() {
        for fail in 1..=4 {
            let mut s = Sink { fail, ..Sink::default() };
            assert_eq!(run(tap(&mut s,0x19,Some(0xe3))),Err(fail));
            if fail == 1 {
                assert_eq!(s.edges,[(0xe3,true),(0xe3,false)]);
            } else {
                assert_eq!(s.edges,[(0xe3,true),(0x19,true),(0x19,false),(0xe3,false)]);
            }
        }
        for fail in 1..=2 {
            let mut s = Sink { fail, ..Sink::default() };
            assert_eq!(run(tap(&mut s,0x28,None)),Err(fail));
            assert_eq!(s.edges,[(0x28,true),(0x28,false)]);
        }
    }
}
