use std::{fs, time::Duration};

// BEGIN transport
fn valid_endpoint(url: &reqwest::Url) -> bool {
    url.scheme() == "https"
        && url.host_str().is_some()
        && url.username().is_empty()
        && url.password().is_none()
        && url.fragment().is_none()
}

pub(crate) fn validate_webdav_url(value: &str) -> bool {
    reqwest::Url::parse(value).is_ok_and(|url| valid_endpoint(&url))
}

fn webdav_redirects() -> reqwest::redirect::Policy {
    reqwest::redirect::Policy::custom(|attempt| {
        let target = attempt.url();
        if attempt.previous().len() < 5
            && valid_endpoint(target)
            && attempt.previous().first().is_some_and(|first| first.origin() == target.origin())
        {
            attempt.follow()
        } else {
            attempt.error("WebDAV redirect refused")
        }
    })
}
async fn confirm_upload(
    value: &str,
    show: impl FnOnce(std::string::String, tokio::sync::oneshot::Sender<bool>),
) -> bool {
    let Ok(url) = reqwest::Url::parse(value) else { return false };
    if !valid_endpoint(&url) {
        return false;
    }
    let (tx, rx) = tokio::sync::oneshot::channel();
    show(url.origin().ascii_serialization(), tx);
    rx.await.unwrap_or(false)
}
// END transport

// BEGIN commands
fn allow_app_command(command: &str, view: &str, window: &str, no_grant: bool) -> bool {
    let sensitive = command.contains("config")
        || command.contains("webdav")
        || command.contains("profile")
        || command.contains("backup")
        || matches!(command,
            "get_clash_info" | "get_runtime_yaml" | "save_proxy_ports" | "get_proxy_view"
            | "patch_clash_mode" | "change_clash_core" | "set_dns_override"
            | "get_runtime_logs" | "get_clash_logs" | "export_diagnostic_info"
            | "copy_clash_env" | "record_selected_node" | "switch_proxy_node"
            | "sync_runtime_providers" | "get_runtime_state" | "open_app_dir");
    !sensitive || (no_grant && view == "main" && window == "main")
}
// END commands

// BEGIN verified-core
fn verify_mihomo_archive(
    metadata: &[u8], tag: &str, alpha: bool, url: &str, archive: &[u8],
) -> anyhow::Result<()> {
    use anyhow::ensure;
    use sha2::{Digest as _, Sha256};
    let release: serde_json::Value = serde_json::from_slice(metadata)?;
    ensure!(release["tag_name"].as_str() == Some(tag)
        && release["draft"].as_bool() == Some(false)
        && release["prerelease"].as_bool() == Some(alpha)
        && (tag == "Prerelease-Alpha") == alpha, "Unexpected Mihomo release");
    let prefix = format!("https://github.com/MetaCubeX/mihomo/releases/download/{tag}/");
    let name = url.strip_prefix(&prefix)
        .filter(|s| !s.is_empty() && !s.contains(['/', '?', '#']))
        .ok_or_else(|| anyhow::anyhow!("Unexpected Mihomo URL"))?;
    let assets = release["assets"].as_array().ok_or_else(|| anyhow::anyhow!("No assets"))?;
    let mut matches = assets.iter().filter(|a| a["name"].as_str() == Some(name));
    let asset = matches.next().ok_or_else(|| anyhow::anyhow!("Mihomo asset not found"))?;
    ensure!(matches.next().is_none() && asset["state"].as_str() == Some("uploaded")
        && asset["browser_download_url"].as_str() == Some(url)
        && !archive.is_empty() && asset["size"].as_u64() == Some(archive.len() as u64),
        "Unexpected Mihomo asset or size");
    use std::fmt::Write as _;
    let mut actual = std::string::String::from("sha256:");
    for byte in Sha256::digest(archive).iter() {
        write!(&mut actual, "{byte:02x}")?;
    }
    ensure!(asset["digest"].as_str() == Some(actual.as_str()), "Mihomo SHA-256 missing or mismatched");
    Ok(())
}
// END verified-core

fn exercise_core_checks() {
    const TAG: &str = "v1.0.0";
    const URL: &str = "https://github.com/MetaCubeX/mihomo/releases/download/v1.0.0/fixture.zip";
    let good = serde_json::json!({"tag_name":TAG,"draft":false,"prerelease":false,
        "assets":[{"name":"fixture.zip","state":"uploaded","size":3,"browser_download_url":URL,
            "digest":"sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}]});
    let check = |r:&serde_json::Value,b:&[u8]| verify_mihomo_archive(&serde_json::to_vec(r).unwrap(), TAG, false, URL, b);
    check(&good, b"abc").unwrap();
    assert!(check(&good, b"abd").is_err());
    assert!(check(&good, b"ab").is_err());
    assert!(verify_mihomo_archive(b"{",TAG,false,URL,b"abc").is_err());
    assert!(verify_mihomo_archive(b"{}",TAG,false,URL,b"abc").is_err());
    for (k,v) in [("state",serde_json::json!("new")), ("size",serde_json::json!(4)),
                  ("name",serde_json::json!("other.zip")),("browser_download_url",serde_json::json!("https://other.invalid/file")),
                  ("digest",serde_json::json!("sha256:00")),("digest",serde_json::Value::Null)] {
        let mut bad = good.clone();
        bad["assets"][0][k] = v;
        assert!(check(&bad,b"abc").is_err());
    }
    for (k,v) in [("tag_name",serde_json::json!("v1.0.1")),("draft",serde_json::json!(true)),
                  ("prerelease",serde_json::json!(true))] {
        let mut bad = good.clone();
        bad[k] = v;
        assert!(check(&bad,b"abc").is_err());
    }
    let mut duplicate = good.clone();
    duplicate["assets"].as_array_mut().unwrap().push(good["assets"][0].clone());
    assert!(check(&duplicate,b"abc").is_err());
    let mut missing = good.clone();
    missing["assets"][0].as_object_mut().unwrap().remove("digest");
    assert!(check(&missing,b"abc").is_err());
    println!("PASS Mihomo archive digest, missing hashes, corruption, release and asset identity");
}

fn verify_fixture(dir: &str) {
    let list = fs::read_to_string(format!("{dir}/fixtures.txt")).unwrap();
    let mut n = 0;
    for line in list.lines() {
        let parts: Vec<_> = line.split(' ').collect();
        let (tag,url,name)=(parts[0],parts[1],parts[2]);
        let data = fs::read(format!("{dir}/{tag}.json")).unwrap();
        let mut archive = fs::read(format!("{dir}/{name}")).unwrap();
        verify_mihomo_archive(&data,tag,tag=="Prerelease-Alpha",url,&archive).unwrap();
        archive[0] ^= 1;
        assert!(verify_mihomo_archive(&data,tag,tag=="Prerelease-Alpha",url,&archive).is_err());
        n+=1;
    }
    assert_eq!(n,4);
    println!("PASS four genuine Windows archives and four corrupted copies");
}

#[tokio::main]
async fn main() {
    let arg = std::env::args().nth(1);
    if let Some(dir) = arg.as_ref().filter(|s| s.as_str() != "--access") {
        verify_fixture(dir);
        return;
    }
    exercise_core_checks();
    session_checks().await;
    for value in ["", "http://localhost", "https://user:pw@localhost", "https://localhost/#fragment", "/backup"] {
        assert!(!validate_webdav_url(value));
    }
    assert!(validate_webdav_url("https://localhost:19443/files"));
    println!("PASS URL input checks");
    // BEGIN command-list
    for name in [
        "patch_clash_config",
        "get_runtime_config",
        "get_runtime_proxy_chain_config",
        "update_proxy_chain_config_in_runtime",
        "save_dns_config",
        "apply_dns_config",
        "get_dns_config_content",
        "validate_dns_config",
        "get_verge_config",
        "patch_verge_config",
        "get_profiles",
        "enhance_profiles",
        "patch_profiles_config",
        "view_profile",
        "patch_profile",
        "create_profile",
        "import_profile",
        "reorder_profile",
        "update_profile",
        "delete_profile",
        "read_profile_file",
        "save_profile_file",
        "create_local_backup",
        "list_local_backup",
        "delete_local_backup",
        "restore_local_backup",
        "import_local_backup",
        "export_local_backup",
        "create_webdav_backup",
        "save_webdav_config",
        "list_webdav_backup",
        "delete_webdav_backup",
        "restore_webdav_backup",
        "get_runtime_yaml",
        "get_clash_info",
    ] {
        for view in ["main","other"] {
            for window in ["main","other"] {
                for no_grant in [true,false] {
                    let expected = view == "main" && window == "main" && no_grant;
                    assert_eq!(allow_app_command(name,view,window,no_grant),expected, "{name}");
                }
            }
        }
    }
    // END command-list
    assert!(allow_app_command("get_app_uptime","other","other",true));
    println!("PASS 35 sensitive commands across 280 window and grant combinations");
    let dest = "https://example.invalid:8443/private?hidden=value";
    assert!(confirm_upload(dest, |origin, tx| {
        assert_eq!(origin, "https://example.invalid:8443");
        tx.send(true).unwrap();
    }).await);
    assert!(!confirm_upload(dest, |_, tx| tx.send(false).unwrap()).await);
    assert!(!confirm_upload(dest, |_, tx| drop(tx)).await);
    for bad in ["http://example.invalid/", "https://user:pw@example.invalid/", "invalid"] {
        assert!(!confirm_upload(bad, |_, _| panic!("invalid URL reached prompt")).await);
    }
    println!("PASS per-upload consent, cancellation, missing response and origin privacy");
    if arg.is_some() { return; }
    let builder = reqwest::Client::builder()
        .use_rustls_tls()
        .https_only(true)
        .redirect(webdav_redirects())
        .timeout(Duration::from_secs(5))
        .user_agent("webdav-loopback-check")
        .no_proxy();
    let pem = fs::read("test-ca.pem").unwrap();
    let client = builder.add_root_certificate(reqwest::Certificate::from_pem(&pem).unwrap())
        .build().unwrap();
    let good = client.get("https://localhost:19443/").send().await.unwrap();
    assert!(good.status().is_success());
    assert!(!good.bytes().await.unwrap().is_empty());
    println!("PASS trusted localhost");
    for (url, name) in [("https://localhost:19444/", "untrusted CA"),
                        ("https://127.0.0.1:19445/", "wrong hostname")] {
        let err = client.get(url).send().await.expect_err("invalid chain was accepted");
        assert!(err.is_connect() && format!("{err:?}").to_lowercase().contains("cert"), "{err:?}");
        println!("PASS rejected {name}");
    }
    assert!(client.get("http://localhost:19443/").send().await.unwrap_err().is_builder());
    println!("PASS rejected HTTP");
    let same = client.get("https://localhost:19446/same").send().await.unwrap();
    assert!(same.status().is_success() && same.url().path() == "/ok");
    assert_eq!(same.text().await.unwrap(), "done");
    println!("PASS same origin redirect");
    for name in ["port", "host", "downgrade", "loop"] {
        let err = client.get(format!("https://localhost:19446/{name}")).send().await.unwrap_err();
        assert!(err.is_redirect() && format!("{err:?}").contains("WebDAV redirect refused"), "{err:?}");
        println!("PASS rejected redirect {name}");
    }
}

use serde::{Deserialize, Deserializer, Serialize, Serializer};
use std::cell::Cell;
use std::future::Future;
tokio::task_local! {
    static ENCRYPTION_ACTIVE: Cell<bool>;
}

pub async fn with_encryption<F, Fut, R>(f: F) -> R
where
    F: FnOnce() -> Fut,
    Fut: Future<Output = R>,
{
    ENCRYPTION_ACTIVE.scope(Cell::new(true), f()).await
}

fn is_encryption_active() -> bool {
    ENCRYPTION_ACTIVE.try_with(|c| c.get()).unwrap_or(false)
}

// BEGIN session
pub fn serialize_session<T: Serialize, S: Serializer>(value: &T, serializer: S) -> Result<S::Ok, S::Error> {
    if is_encryption_active() {
        return serializer.serialize_none();
    }
    value.serialize(serializer)
}

pub fn deserialize_session<'de, T: Deserialize<'de> + Default, D: Deserializer<'de>>(d: D) -> Result<T, D::Error> {
    if is_encryption_active() {
        let _ = serde::de::IgnoredAny::deserialize(d)?;
        return Ok(T::default());
    }
    T::deserialize(d)
}
// END session

#[derive(Serialize, Deserialize, Debug, Default, PartialEq)]
#[serde(default)]
struct Fixture {
    theme: String,
    #[serde(serialize_with="serialize_session", deserialize_with="deserialize_session",skip_serializing_if="Option::is_none",default)]
    webdav_url: Option<String>,
    #[serde(serialize_with="serialize_session", deserialize_with="deserialize_session",skip_serializing_if="Option::is_none",default)]
    webdav_username: Option<String>,
    #[serde(serialize_with="serialize_session", deserialize_with="deserialize_session",skip_serializing_if="Option::is_none",default)]
    webdav_password: Option<String>,
}
async fn session_checks() {
    let cfg = Fixture {
        theme:"dark".into(),
        webdav_url:Some("https://test.invalid/fixture".into()),
        webdav_username:Some("sample-user".into()),
        webdav_password:Some("sample-password".into()),
    };
    let roundtrip = |s:&str| serde_json::from_str::<Fixture>(s).unwrap();
    let ipc = serde_json::to_string(&cfg).unwrap();
    assert_eq!(roundtrip(&ipc),cfg);
    let expected = Fixture {theme:"dark".into(), ..Default::default()};
    let disk = with_encryption(||async{ serde_json::to_string(&cfg).unwrap() }).await;
    assert!(!disk.contains("sample-") && !disk.contains("test.invalid"));
    assert_eq!(roundtrip(&disk), expected);
    assert_eq!(with_encryption(||async{roundtrip(&ipc)}).await, expected);
    assert_eq!(with_encryption(||async{roundtrip(&disk)}).await, expected);
    assert_eq!(roundtrip(&ipc), cfg);
    assert_eq!(with_encryption(||async{serde_json::to_string(&Fixture::default()).unwrap()}).await, r#"{"theme":""}"#);
    println!("PASS session-only WebDAV, discard legacy values, keep unrelated settings and IPC");
}
