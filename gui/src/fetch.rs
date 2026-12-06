//! Version lists and wheel checks from PyPI, python.org, GitHub and extras.wxpython.org.
//! Every function returns an error string instead of failing: the form works without any of them.

use std::collections::HashMap;
use std::sync::{Arc, OnceLock};
use std::time::Duration;

use serde_json::Value;
use ureq::tls::{Certificate, RootCerts, TlsConfig, TlsProvider};
use ureq::{Agent, Proxy};

use crate::versions;

/// A package's versions on PyPI, newest first, with each one's requires_python and Linux wheel files.
#[derive(Debug, Clone, Default)]
pub struct PypiInfo {
    pub latest: String,
    pub versions: Vec<String>,
    pub requires_python: HashMap<String, String>,
    pub linux_wheels: HashMap<String, Vec<String>>,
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
            let wheels: Vec<String> = files
                .iter()
                .filter_map(|f| f["filename"].as_str())
                .filter(|name| name.ends_with(".whl") && name.contains("linux"))
                .map(str::to_string)
                .collect();
            if !wheels.is_empty() {
                info.linux_wheels.insert(version.clone(), wheels);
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

/// Whether a wheel file name is wxPython `wx` for this Python ABI and machine, as uv would pick it.
pub fn is_wx_wheel(name: &str, wx: &str, abi: &str, arch: &str) -> bool {
    let name = name.to_lowercase();
    name.starts_with(&format!("wxpython-{}-", wx.to_lowercase()))
        && name.ends_with(".whl")
        && name.contains(&format!("-{abi}-"))
        && name.contains(arch)
}

/// Whether a wheel index page lists a wxPython wheel for this version, Python and machine,
/// as select_wxpython_wheel_index checks it.
pub fn page_has_wheel(html: &str, wx: &str, abi: &str, arch: &str) -> bool {
    html.split(['"', '>', '<', '/', '#'])
        .any(|part| is_wx_wheel(part, wx, abi, arch))
}

/// Whether a wheel index (a URL or a local folder) has a matching wheel; None when it can't be read.
pub fn index_has_wheel(index: &str, wx: &str, python: &str, arch: &str) -> Option<bool> {
    let abi = versions::python_abi(python);
    if !(index.starts_with("https://") || index.starts_with("http://")) {
        let dir = std::fs::read_dir(index).ok()?;
        return Some(
            dir.flatten()
                .any(|e| is_wx_wheel(&e.file_name().to_string_lossy(), wx, &abi, arch)),
        );
    }
    let url = if index.ends_with('/') {
        index.to_string()
    } else {
        format!("{index}/")
    };
    let html = get(&url).ok()?;
    Some(page_has_wheel(&html, wx, &abi, arch))
}

/// Whether a PsychoPy version that isn't on PyPI is a tag of its GitHub repository, which the
/// installer also takes (check_pypi_for_version); None when GitHub can't be asked.
pub fn psychopy_tag_exists(version: &str) -> Option<bool> {
    match get(&format!(
        "https://api.github.com/repos/psychopy/psychopy/git/refs/tags/{version}"
    )) {
        // A prefix matches several tags and gives an array; only an exact tag is an object.
        Ok(body) => Some(body.trim_start().starts_with('{') && body.contains("\"ref\"")),
        Err(e) if e.starts_with("HTTP 404") => Some(false),
        Err(_) => None,
    }
}

/// Where the installer looks for a prebuilt wxPython, in its order (install_prebuilt_wxpython).
#[derive(Debug, Clone, Default)]
pub struct WheelSources {
    /// Wheels an earlier run built for this system.
    pub local_dir: String,
    /// PyPI's Linux wheels of the chosen version.
    pub pypi_wheels: Vec<String>,
    /// extras.wxpython.org's folder for this system.
    pub extras_page: String,
    /// This installer release's wheel pages for this system and the ones it is based on.
    pub release_pages: Vec<String>,
}

/// The first source with a matching wheel, or None when the installer would build wxPython.
pub fn find_prebuilt_wx(
    sources: &WheelSources,
    wx: &str,
    python: &str,
    arch: &str,
) -> Option<String> {
    let abi = versions::python_abi(python);
    if let Ok(dir) = std::fs::read_dir(&sources.local_dir)
        && dir
            .flatten()
            .any(|e| is_wx_wheel(&e.file_name().to_string_lossy(), wx, &abi, arch))
    {
        return Some("a wheel built by an earlier installation".into());
    }
    if sources
        .pypi_wheels
        .iter()
        .any(|name| is_wx_wheel(name, wx, &abi, arch))
    {
        return Some("PyPI".into());
    }
    if !sources.extras_page.is_empty()
        && let Ok(html) = get(&sources.extras_page)
        && page_has_wheel(&html, wx, &abi, arch)
    {
        return Some("extras.wxpython.org".into());
    }
    sources
        .release_pages
        .iter()
        .any(|page| get(page).is_ok_and(|html| page_has_wheel(&html, wx, &abi, arch)))
        .then(|| "this installer's release".into())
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
<a href="https://github.com/x/releases/download/v3.5.0/wxpython-4.3.2-1ubuntu24-cp310-cp310-linux_x86_64.whl#sha256=ab">w</a>
<a href="wxPython-4.2.0-cp39-cp39-linux_x86_64.whl">y</a>"#;
        assert!(page_has_wheel(html, "4.2.1", "cp310", "x86_64"));
        assert!(!page_has_wheel(html, "4.2.1", "cp310", "aarch64"));
        assert!(!page_has_wheel(html, "4.2.1", "cp39", "x86_64"));
        assert!(page_has_wheel(html, "4.2.0", "cp39", "x86_64"));
        assert!(page_has_wheel(html, "4.3.2", "cp310", "x86_64"));
        assert!(!page_has_wheel(html, "4.3.3", "cp310", "x86_64"));
        assert!(is_wx_wheel(
            "wxpython-4.3.2-cp311-cp311-manylinux_2_28_aarch64.whl",
            "4.3.2",
            "cp311",
            "aarch64"
        ));
        assert!(!is_wx_wheel(
            "wxpython-4.3.2-cp311-cp311-win_amd64.whl",
            "4.3.2",
            "cp311",
            "x86_64"
        ));
    }

    #[test]
    fn keeps_pypi_linux_wheels() {
        let json = r#"{"info":{"version":"1.0"},"releases":{"1.0":[
            {"filename":"x-1.0-cp310-cp310-win_amd64.whl"},
            {"filename":"x-1.0-cp310-cp310-manylinux_2_28_x86_64.whl"},{"filename":"x-1.0.tar.gz"}]}}"#;
        let info = parse_pypi(json).unwrap();
        assert_eq!(
            info.linux_wheels["1.0"],
            ["x-1.0-cp310-cp310-manylinux_2_28_x86_64.whl"]
        );
    }

    #[test]
    fn local_wheel_folders_count_as_indexes() {
        let dir = std::env::temp_dir().join(format!("wxtest-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("wxPython-4.2.1-cp39-cp39-linux_x86_64.whl"), b"").unwrap();
        let path = dir.to_string_lossy().to_string();
        assert_eq!(index_has_wheel(&path, "4.2.1", "3.9", "x86_64"), Some(true));
        assert_eq!(
            index_has_wheel(&path, "4.2.1", "3.10", "x86_64"),
            Some(false)
        );
        let sources = WheelSources {
            local_dir: path,
            ..WheelSources::default()
        };
        assert_eq!(
            find_prebuilt_wx(&sources, "4.2.1", "3.9.2", "x86_64").as_deref(),
            Some("a wheel built by an earlier installation")
        );
        assert_eq!(find_prebuilt_wx(&sources, "4.2.1", "3.10", "x86_64"), None);
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
