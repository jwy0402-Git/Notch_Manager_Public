//! 원격 등록 상태 기계 — 두 세션을 직접 이어 본다(서버 없음).

use nb_remote::pairing::{PairCode, PairEvent, PairIdentity, PairingSession, Role};

fn id(alias: &str, platform: &str, fp_char: char) -> PairIdentity {
    PairIdentity { alias: alias.into(), model: "test".into(), platform: platform.into(), fingerprint: fp_char.to_string().repeat(64) }
}

fn sends(events: &[PairEvent]) -> Vec<String> {
    events.iter().filter_map(|e| if let PairEvent::Send(d) = e { Some(d.clone()) } else { None }).collect()
}

/// 서로의 Send를 상대에게 넘기며 Verify까지 진행한다.
fn run_to_verify(owner: &mut PairingSession, joiner: &mut PairingSession) -> (Vec<PairEvent>, Vec<PairEvent>) {
    let mut to_joiner = sends(&owner.start());
    let mut to_owner = sends(&joiner.start());
    let (mut owner_events, mut joiner_events) = (vec![], vec![]);
    for _ in 0..4 {
        let mut next_to_owner = vec![];
        let mut next_to_joiner = vec![];
        for d in to_owner.drain(..) {
            let ev = owner.on_data(&d);
            next_to_joiner.extend(sends(&ev));
            owner_events.extend(ev);
        }
        for d in to_joiner.drain(..) {
            let ev = joiner.on_data(&d);
            next_to_owner.extend(sends(&ev));
            joiner_events.extend(ev);
        }
        to_owner = next_to_owner;
        to_joiner = next_to_joiner;
    }
    (owner_events, joiner_events)
}

fn verify_of(events: &[PairEvent]) -> Option<(PairIdentity, String)> {
    events.iter().find_map(|e| if let PairEvent::Verify { peer, sas } = e { Some((peer.clone(), sas.clone())) } else { None })
}

#[test]
fn code_format_round_trips() {
    let code = PairCode::generate("37");
    let shown = code.display();
    assert_eq!(shown.len(), 2 + 1 + 4 + 1 + 4);
    assert_eq!(PairCode::parse(&shown), Some(code.clone()));
    assert_eq!(PairCode::parse(&shown.replace('-', " ")), Some(code.clone()));
    assert_eq!(PairCode::parse(" 37 - 1234 5678 "), Some(PairCode { nameplate: "37".into(), secret: "12345678".into() }));
    assert_eq!(PairCode::parse("3712345678"), None, "nameplate needs a separator");
    assert_eq!(PairCode::parse("37-1234-567"), None);
    assert_eq!(PairCode::parse("7-1234-5678"), None);
}

#[test]
fn both_approve_gives_same_key_and_sas() {
    let code = PairCode::generate("42");
    let mac = id("MacBook Pro", "macos", 'A');
    let win = id("Windows PC", "windows", 'B');
    let mut owner = PairingSession::new(Role::Owner, &code, mac.clone());
    let mut joiner = PairingSession::new(Role::Joiner, &code, win.clone());
    let (oe, je) = run_to_verify(&mut owner, &mut joiner);
    let (seen_by_owner, sas_owner) = verify_of(&oe).expect("owner verify");
    let (seen_by_joiner, sas_joiner) = verify_of(&je).expect("joiner verify");
    assert_eq!(seen_by_owner, win);
    assert_eq!(seen_by_joiner, mac);
    assert_eq!(sas_owner, sas_joiner, "both screens show the same confirmation code");
    assert_eq!(sas_owner.len(), 9);

    let o1 = owner.decide(true);
    let j_confirm = sends(&o1);
    assert!(!o1.iter().any(|e| matches!(e, PairEvent::Done { .. })), "one approval is not enough");
    let j1 = joiner.decide(true);
    let o_confirm = sends(&j1);
    let mut done_joiner: Vec<PairEvent> = j1;
    for d in j_confirm { done_joiner.extend(joiner.on_data(&d)); }
    let mut done_owner = vec![];
    for d in o_confirm { done_owner.extend(owner.on_data(&d)); }
    let key = |evs: &[PairEvent]| evs.iter().find_map(|e| if let PairEvent::Done { key, .. } = e { Some(key.clone()) } else { None });
    let (ko, kj) = (key(&done_owner).expect("owner done"), key(&done_joiner).expect("joiner done"));
    assert_eq!(ko, kj, "both derive the same pairing secret without sending it");
    assert!(owner.is_finished() && joiner.is_finished());
}

#[test]
fn wrong_code_fails_before_any_identity_is_revealed() {
    let mut owner = PairingSession::new(Role::Owner, &PairCode { nameplate: "42".into(), secret: "11112222".into() }, id("Mac", "macos", 'A'));
    let mut joiner = PairingSession::new(Role::Joiner, &PairCode { nameplate: "42".into(), secret: "11112223".into() }, id("Eve", "windows", 'E'));
    let (oe, je) = run_to_verify(&mut owner, &mut joiner);
    assert!(verify_of(&oe).is_none() && verify_of(&je).is_none());
    assert!(oe.iter().any(|e| matches!(e, PairEvent::Failed(r) if r == "code mismatch")), "{oe:?}");
}

#[test]
fn rejection_on_either_side_fails_both() {
    let code = PairCode::generate("55");
    let mut owner = PairingSession::new(Role::Owner, &code, id("Mac", "macos", 'A'));
    let mut joiner = PairingSession::new(Role::Joiner, &code, id("Win", "windows", 'B'));
    run_to_verify(&mut owner, &mut joiner);
    let j = joiner.decide(false);
    assert!(j.iter().any(|e| matches!(e, PairEvent::Failed(_))));
    let mut owner_events = owner.decide(true);
    for d in sends(&j) { owner_events.extend(owner.on_data(&d)); }
    assert!(owner_events.iter().any(|e| matches!(e, PairEvent::Failed(r) if r.contains("other device"))), "{owner_events:?}");
    assert!(!owner_events.iter().any(|e| matches!(e, PairEvent::Done { .. })));
}

#[test]
fn pairing_with_itself_is_refused() {
    let code = PairCode::generate("66");
    let me = id("Mac", "macos", 'A');
    let mut owner = PairingSession::new(Role::Owner, &code, me.clone());
    let mut joiner = PairingSession::new(Role::Joiner, &code, me);
    let (oe, _) = run_to_verify(&mut owner, &mut joiner);
    assert!(oe.iter().any(|e| matches!(e, PairEvent::Failed(r) if r.contains("fingerprint"))), "{oe:?}");
}

#[test]
fn garbage_input_fails_cleanly() {
    let mut s = PairingSession::new(Role::Owner, &PairCode::generate("77"), id("Mac", "macos", 'A'));
    assert!(matches!(s.on_data("{not json").as_slice(), [PairEvent::Failed(_)]));
    assert!(s.on_data(r#"{"k":"pake","m":"AAAA"}"#).is_empty(), "finished sessions ignore input");
}
