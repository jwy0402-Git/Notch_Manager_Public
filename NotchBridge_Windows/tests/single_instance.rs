//! 같은 데이터 폴더의 두 번째 Agent 코어는 시작하지 않는다(room 빼앗기·신뢰 목록 덮어쓰기 방지).

use std::sync::Arc;

use notchbridge_windows::core::{Core, CoreOptions};
use notchbridge_windows::store::Store;

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn second_core_on_same_data_dir_is_refused() {
    let dir = std::env::temp_dir().join(format!("nbw-single-{:x}", rand::random::<u64>()));
    let store = Arc::new(Store::open(dir.clone()).unwrap());
    let mut s = store.settings();
    s.receive_dir = Some(dir.join("recv"));
    store.save_settings(&s).unwrap();
    let options = || CoreOptions { bind: "127.0.0.1".parse().unwrap(), ports: vec![0], discovery: false };
    let (first, _rx) = Core::start(store.clone(), options()).await.unwrap();
    let second = Core::start(Arc::new(Store::open(dir.clone()).unwrap()), options()).await;
    let err = second.err().expect("second instance must be refused").to_string();
    assert!(err.contains("이미 실행 중"), "{err}");
    first.service.stop();
    drop(first);
    let third = Core::start(store, options()).await;
    assert!(third.is_ok(), "lock is released when the first agent ends");
    let _ = std::fs::remove_dir_all(dir);
}
