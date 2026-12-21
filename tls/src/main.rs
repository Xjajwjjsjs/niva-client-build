use std::{fs, time::Duration};

#[tokio::main]
async fn main() {
    let builder = reqwest::Client::builder()
        .use_rustls_tls()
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
}
