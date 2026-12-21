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

#[tokio::main]
async fn main() {
    for value in ["", "http://localhost", "https://user:pw@localhost", "https://localhost/#fragment", "/backup"] {
        assert!(!validate_webdav_url(value));
    }
    assert!(validate_webdav_url("https://localhost:19443/files"));
    println!("PASS URL input checks");
    for name in ["save_webdav_config", "create_webdav_backup", "get_verge_config", "get_runtime_yaml",
                 "restore_local_backup", "read_profile_file", "import_profile", "patch_clash_config"] {
        assert!(allow_app_command(name,"main","main",true));
        assert!(!allow_app_command(name,"main","child",true));
        assert!(!allow_app_command(name,"child","main",true));
        assert!(!allow_app_command(name,"main","main",false));
    }
    assert!(allow_app_command("get_app_uptime","other","other",true));
    println!("PASS command guard truth table");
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
