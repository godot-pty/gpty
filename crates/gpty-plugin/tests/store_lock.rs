//! Cross-process write lock on the installed-plugin store.
//!
//! `upsert`, `set_enabled` and `remove` each rewrite the whole `plugins.json`
//! from a read-modify-write. Two processes doing that concurrently must not
//! erase each other's updates: the store's sibling lock file serializes them.

use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant};

use gpty_plugin::store::PluginStore;

const CHILD_ENV: &str = "GPTY_PLUGIN_LOCK_RACE_CHILD";
const ITERATIONS: usize = 300;

fn wait_until(path: &Path) {
    let deadline = Instant::now() + Duration::from_secs(10);
    while !path.exists() {
        assert!(
            Instant::now() < deadline,
            "timed out waiting for {}",
            path.display()
        );
        std::thread::sleep(Duration::from_millis(2));
    }
}

#[test]
fn store_lock_serializes_concurrent_writers_across_processes() {
    let tmp = tempfile::Builder::new()
        .prefix("gpty-plugin-lock-race-")
        .tempdir()
        .expect("temp dir");
    let store_path: PathBuf = tmp.path().join("plugins.json");
    let store = PluginStore::at(store_path.clone());
    store.upsert("owner/a", "rev0000", &[], &[]).unwrap();
    store.upsert("owner/b", "rev0000", &[], &[]).unwrap();
    store.upsert("owner/c", "rev0000", &[], &[]).unwrap();

    let ready = tmp.path().join("child-ready");
    let go = tmp.path().join("child-go");
    let mut child = Command::new(std::env::current_exe().expect("current test binary"))
        .args(["--exact", "lock_race_child_writer", "--nocapture"])
        .env(CHILD_ENV, &store_path)
        .spawn()
        .expect("spawn child writer");

    wait_until(&ready);
    std::fs::write(&go, b"go").unwrap();

    for i in 1..=ITERATIONS {
        store.set_enabled("owner/b", i % 2 == 0).unwrap();
        if i == ITERATIONS / 2 {
            assert!(store.remove("owner/c").unwrap());
        }
    }

    let status = child.wait().expect("wait for child writer");
    assert!(status.success(), "child writer failed: {status}");

    let records = store.records().unwrap();
    let a = records
        .iter()
        .find(|record| record.id == "owner/a")
        .expect("owner/a survived the race");
    assert_eq!(
        a.revision,
        format!("rev{ITERATIONS:04}"),
        "the child's last upsert must survive the parent's writes"
    );
    let b = records
        .iter()
        .find(|record| record.id == "owner/b")
        .expect("owner/b survived the race");
    assert_eq!(b.enabled, ITERATIONS.is_multiple_of(2));
    assert!(
        !records.iter().any(|record| record.id == "owner/c"),
        "the removed record must not be resurrected by the other writer"
    );
}

/// The child half of the race test: re-invoked from the same test binary with
/// a private store path. A plain test run has no env var and does nothing.
#[test]
fn lock_race_child_writer() {
    let Ok(store_path) = std::env::var(CHILD_ENV) else {
        return;
    };
    let store_path = PathBuf::from(store_path);
    let dir = store_path.parent().expect("store path has a parent");
    std::fs::write(dir.join("child-ready"), b"ready").unwrap();
    wait_until(&dir.join("child-go"));

    let store = PluginStore::at(store_path);
    for i in 1..=ITERATIONS {
        store
            .upsert("owner/a", &format!("rev{i:04}"), &[], &[])
            .unwrap();
    }
}
