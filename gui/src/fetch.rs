//! Version lists and wheel checks from PyPI, python.org, GitHub and extras.wxpython.org.
//! Every function returns an error string instead of failing: the form works without any of them.

use std::collections::HashMap;
use std::sync::{Arc, OnceLock};
use std::time::Duration;

use serde_json::Value;
use ureq::tls::{Certificate, RootCerts, TlsConfig, TlsProvider};
use ureq::{Agent, Proxy};

use crate::versions;

/// A package's versions on PyPI, newest first, with each one's requires_python.
#[derive(Debug, Clone, Default)]
pub struct PypiInfo {
    pub latest: String,
    pub versions: Vec<String>,
    pub requires_python: HashMap<String, String>,
}

/// One agent with the system's CA certificates (proxies that inspect TLS install theirs there),
/// and one with Mozilla's, for systems whose certificate store can't be read.
fn agents() -> &'static [Agent] {
    static AGENTS: OnceLock<Vec<Agent>> = OnceLock::new();
    AGENTS.get_or_init(|| {
        // ring builds without CMake; post-quantum key exchange, the reason it is deprecated, doesn't matter for
        // reading public version lists.
        #[allow(deprecated)]
        let crypto = Arc::new(rustls::crypto::ring::default_provider());
        let agent = |roots: RootCerts| {
            let tls = TlsConfig::builder()
                .provider(TlsProvider::Rustls)
                .root_certs(roots)
                .unversioned_rustls_crypto_provider(crypto.clone())
                .build();
            Agent::config_builder()
                .tls_config(tls)
                .proxy(Proxy::try_from_env())
                .timeout_global(Some(Duration::from_secs(20)))
                .user_agent("psychopy_linux_installer_gui")
                .build()
                .new_agent()
        };
        let native: Vec<Certificate<'static>> = rustls_native_certs::load_native_certs()
            .certs
            .into_iter()
            .map(|cert| Certificate::from_der(cert.as_ref()).to_owned())
            .collect();
        let mut agents = Vec::new();
        if !native.is_empty() {
            agents.push(agent(RootCerts::new_with_certs(&native)));
        }
        agents.push(agent(RootCerts::WebPki));
        agents
    })
}

/// The body of a GET, trying each agent until one gets an answer.
pub fn get(url: &str) -> Result<String, String> {
    let mut last_error = String::from("no connection");
    for agent in agents() {
        match agent
            .get(url)
            .header("Accept", "application/json, text/html;q=0.9, */*;q=0.5")
            .call()
        {
            Ok(mut response) => {
                return response
                    .body_mut()
                    .with_config()
                    .limit(32 * 1024 * 1024)
                    .read_to_string()
                    .map_err(|e| e.to_string());
            }
            // An HTTP error status is an answer; another agent would get the same one.
            Err(ureq::Error::StatusCode(code)) => return Err(format!("HTTP {code} from {url}")),
            Err(e) => last_error = e.to_string(),
        }
    }
    Err(last_error)
}

pub fn parse_pypi(json: &str) -> Result<PypiInfo, String> {
    let value: Value = serde_json::from_str(json).map_err(|e| e.to_string())?;
    let latest = value["info"]["version"]
        .as_str()
        .unwrap_or_default()
        .to_string();
    let mut info = PypiInfo {
        latest,
        ..PypiInfo::default()
    };
    if let Some(releases) = value["releases"].as_object() {
        for (version, files) in releases {
            // Yanked or file-less releases can't be installed.
            let files = files.as_array().map(Vec::as_slice).unwrap_or_default();
            if files.is_empty() || files.iter().all(|f| f["yanked"].as_bool() == Some(true)) {
                continue;
            }
            if let Some(spec) = files.iter().find_map(|f| f["requires_python"].as_str()) {
                info.requires_python
                    .insert(version.clone(), spec.to_string());
            }
            info.versions.push(version.clone());
        }
    }
    versions::sort_desc(&mut info.versions);
    if info.latest.is_empty() && info.versions.is_empty() {
        return Err("unexpected answer from PyPI".into());
    }
    Ok(info)
}

pub fn pypi(package: &str) -> Result<PypiInfo, String> {
    parse_pypi(&get(&format!("https://pypi.org/pypi/{package}/json"))?)
}

/// The `href="NAME/"` folder links of a directory listing.
pub fn folder_links(html: &str) -> Vec<String> {
    let mut folders = Vec::new();
    for part in html.split("href=\"").skip(1) {
        let Some(end) = part.find('"') else { continue };
        let link = &part[..end];
        if let Some(name) = link.strip_suffix('/')
            && !name.is_empty()
            && !name.contains('/')
            && !name.starts_with('.')
            && !name.starts_with('?')
            && !name.contains("Parent")
        {
            folders.push(name.to_string());
        }
    }
    folders.dedup();
    folders
}

/// Patch releases 3.8.x to 3.MAX.x listed on python.org, newest first.
pub fn parse_python_versions(html: &str, max_minor: u64) -> Vec<String> {
    let mut found: Vec<String> = folder_links(html)
        .into_iter()
        .filter(|v| {
            let parts: Vec<&str> = v.split('.').collect();
            parts.len() == 3
                && versions::python_minor(v).is_some_and(|minor| (8..=max_minor).contains(&minor))
        })
        .collect();
    versions::sort_desc(&mut found);
    found
}

pub fn python_versions(max_minor: u64) -> Result<Vec<String>, String> {
    Ok(parse_python_versions(
        &get("https://www.python.org/ftp/python/")?,
        max_minor,
    ))
}

/// psychopy/psychopy releases that carry a Studio AppImage, newest first (get_latest_studio_version).
pub fn parse_studio_versions(json: &str) -> Result<Vec<String>, String> {
    let value: Value = serde_json::from_str(json).map_err(|e| e.to_string())?;
    let releases = value.as_array().ok_or("unexpected answer from GitHub")?;
    Ok(releases
        .iter()
        .filter(|r| r["prerelease"].as_bool() != Some(true) && r["draft"].as_bool() != Some(true))
        .filter(|r| {
            r["assets"].as_array().is_some_and(|assets| {
                assets.iter().any(|a| {
                    a["name"].as_str().is_some_and(|n| {
                        n.starts_with("PsychoPy_Studio_") && n.ends_with(".AppImage")
                    })
                })
            })
        })
        .filter_map(|r| r["tag_name"].as_str().map(str::to_string))
        .collect())
}

pub fn studio_versions() -> Result<Vec<String>, String> {
    parse_studio_versions(&get(
        "https://api.github.com/repos/psychopy/psychopy/releases?per_page=100",
    )?)
}

pub fn extras_folders(extras_url: &str) -> Result<Vec<String>, String> {
    let mut folders = folder_links(&get(&format!("{extras_url}/"))?);
    folders.sort();
    if folders.is_empty() {
        return Err("no folders listed".into());
    }
    Ok(folders)
}

/// Whether a wheel index page lists a wxPython wheel for this version and Python, as select_wxpython_wheel_index checks.
pub fn page_has_wheel(html: &str, wx: &str, abi: &str) -> bool {
    let wanted = format!("wxpython-{}-", wx.to_lowercase());
    html.lines().any(|line| {
        let line = line.to_lowercase();
        line.find(&wanted).is_some_and(|start| {
            let rest = &line[start..];
            rest.find(abi).is_some_and(|i| rest[i..].contains(".whl"))
        })
    })
}

/// None for indexes that can't be checked (local folders, unreachable pages).
pub fn index_has_wheel(index: &str, wx: &str, python: &str) -> Option<bool> {
    if !(index.starts_with("https://") || index.starts_with("http://")) {
        return None;
    }
    let url = if index.ends_with('/') {
        index.to_string()
    } else {
        format!("{index}/")
    };
    let html = get(&url).ok()?;
    Some(page_has_wheel(&html, wx, &versions::python_abi(python)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_pypi_releases() {
        let json = r#"{"info":{"version":"2026.2.0"},"releases":{
            "2024.1.4":[{"requires_python":">=3.8, <3.11","yanked":false}],
            "2026.2.0":[{"requires_python":">=3.10","yanked":false}],
            "2025.1.0":[{"requires_python":null,"yanked":true}],
            "0.1":[]}}"#;
        let info = parse_pypi(json).unwrap();
        assert_eq!(info.latest, "2026.2.0");
        assert_eq!(info.versions, ["2026.2.0", "2024.1.4"]);
        assert_eq!(info.requires_python["2024.1.4"], ">=3.8, <3.11");
        assert!(parse_pypi("not json").is_err());
    }

    #[test]
    fn parses_directory_listings() {
        let html = r#"<a href="../">Parent Directory</a>
            <a href="3.10.14/">3.10.14/</a><a href="3.11.9/">x</a><a href="3.12.1/">x</a>
            <a href="3.7.9/">x</a><a href="3.10/">x</a><a href="3.8.20/">x</a><a href="file.txt">f</a>"#;
        assert_eq!(
            parse_python_versions(html, 11),
            ["3.11.9", "3.10.14", "3.8.20"]
        );
        assert_eq!(
            folder_links(r#"<a href="ubuntu-24.04/">u</a><a href="?C=N">s</a>"#),
            ["ubuntu-24.04"]
        );
    }

    #[test]
    fn parses_studio_releases() {
        let json = r#"[
            {"tag_name":"2026.2.1","prerelease":true,"draft":false,"assets":[{"name":"PsychoPy_Studio_2026.2.1.AppImage"}]},
            {"tag_name":"2026.2.0","prerelease":false,"draft":false,"assets":[{"name":"PsychoPy_Studio_2026.2.0.AppImage"}]},
            {"tag_name":"2025.1.1","prerelease":false,"draft":false,"assets":[{"name":"StandalonePsychoPy.exe"}]}]"#;
        assert_eq!(parse_studio_versions(json).unwrap(), ["2026.2.0"]);
    }

    #[test]
    fn finds_matching_wheels() {
        let html = r#"<a href="wxPython-4.2.1-cp310-cp310-linux_x86_64.whl">x</a>
<a href="wxPython-4.2.0-cp39-cp39-linux_x86_64.whl">y</a>"#;
        assert!(page_has_wheel(html, "4.2.1", "cp310"));
        assert!(!page_has_wheel(html, "4.2.1", "cp39"));
        assert!(page_has_wheel(html, "4.2.0", "cp39"));
        assert!(!page_has_wheel(html, "4.3.2", "cp310"));
    }
}
