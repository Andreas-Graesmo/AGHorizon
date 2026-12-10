fn main() {
    tauri_build::build();
    // The API keys built into the app (lib.rs: option_env!): from the environment, else from secrets.json at the
    // repository's root, as the Android TV build reads it. When Xcode runs the build (tauri ios xcode-script), only
    // part of the environment gets here: TMDB_API_KEY and OPENSUBTITLES_API_KEY don't, so secrets.json it is.
    let secrets: serde_json::Value = std::fs::read_to_string("../../secrets.json")
        .ok()
        .and_then(|t| serde_json::from_str(&t).ok())
        .unwrap_or_default();
    for (env, field) in [("TMDB_API_KEY", "tmdbApiKey"), ("OPENSUBTITLES_API_KEY", "opensubtitlesApiKey")] {
        println!("cargo:rerun-if-env-changed={env}");
        let set = std::env::var(env).map(|v| !v.is_empty()).unwrap_or(false);
        if let (false, Some(v)) = (set, secrets.get(field).and_then(|v| v.as_str()).filter(|v| !v.is_empty())) {
            println!("cargo:rustc-env={env}={v}");
        }
    }
    println!("cargo:rerun-if-changed=../../secrets.json");
    // the app's version is package.json's: rebuild when it changes
    println!("cargo:rerun-if-changed=../../package.json");
}
