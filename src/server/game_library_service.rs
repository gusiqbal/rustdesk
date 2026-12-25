// The games installed on this computer, for the controlling side's game library.
// ponytail: Steam only. Another store is a second scan and a second way to start, when someone has games there.

use base::message_proto::Game;
use hbb_common::{bail, ResultType};
use std::{
    fs,
    path::{Path, PathBuf},
};

const STEAM: &str = "steam";
// The directory of a Steam folder that holds its game manifests.
const APPS_DIR: &str = "steamapps";
// Steam installs these beside the games, and a manifest does not say which of the two it is.
const NOT_GAMES: [&str; 3] = ["Steamworks ", "Proton ", "Steam Linux Runtime"];
// Portrait artwork first, the store banner when Steam has no portrait.
const COVER_FILES: [&str; 2] = ["library_600x900.jpg", "header.jpg"];
// Artwork is a few hundred kilobytes. A file far beyond that is not worth the other side's wait.
const MAX_COVER_BYTES: u64 = 2 * 1024 * 1024;

pub(super) fn is_supported() -> bool {
    steam_root().is_some()
}

pub(super) fn list() -> Vec<Game> {
    steam_root()
        .map(|root| steam_games(&root))
        .unwrap_or_default()
}

/// The artwork Steam keeps for these games, as image files read one at a time: a library can hold hundreds.
pub(super) fn covers(games: &[Game]) -> impl Iterator<Item = (&Game, Vec<u8>)> + '_ {
    let root = steam_root();
    games.iter().filter_map(move |game| {
        let path = cover_path(root.as_deref()?, &game.id)?;
        let is_sendable = fs::metadata(&path).ok()?.len() <= MAX_COVER_BYTES;
        let image = is_sendable.then(|| fs::read(path).ok()).flatten()?;
        Some((game, image))
    })
}

/// Starts a game the other computer picked.
pub(super) fn launch(game: &Game) -> ResultType<()> {
    let Some(root) = steam_root() else {
        bail!("Steam is not installed");
    };
    if !is_listed(&root, game) {
        bail!("Not an installed game: {:?} {:?}", game.store, game.id);
    }
    start_steam(&root, &game.id)
}

// The request is the other computer's: it may start only what this one listed.
fn is_listed(root: &Path, game: &Game) -> bool {
    steam_games(root)
        .iter()
        .any(|own| own.store == game.store && own.id == game.id)
}

fn steam_games(root: &Path) -> Vec<Game> {
    let mut games: Vec<Game> = libraries(root)
        .iter()
        .flat_map(|library| installed(library))
        .collect();
    games.sort_by_key(|game| game.name.to_lowercase());
    games
}

/// The folders Steam installs games into. Each holds a `steamapps` directory.
fn libraries(root: &Path) -> Vec<PathBuf> {
    let index =
        fs::read_to_string(root.join(APPS_DIR).join("libraryfolders.vdf")).unwrap_or_default();
    let mut folders: Vec<PathBuf> = vdf_values(&index, "path").map(PathBuf::from).collect();
    // The index lists Steam's own folder too, so this is only for a missing or older index.
    if folders.is_empty() {
        folders.push(root.to_owned());
    }
    folders
}

fn installed(library: &Path) -> Vec<Game> {
    let Ok(entries) = fs::read_dir(library.join(APPS_DIR)) else {
        return Vec::new();
    };
    entries
        .flatten()
        .filter(|entry| {
            let name = entry.file_name();
            name.to_string_lossy().starts_with("appmanifest_")
        })
        .filter_map(|entry| game_of_manifest(&fs::read_to_string(entry.path()).ok()?))
        .collect()
}

fn game_of_manifest(manifest: &str) -> Option<Game> {
    // A number, so that only digits ever reach Steam's command line.
    let id: u32 = vdf_values(manifest, "appid").next()?.parse().ok()?;
    let name = vdf_values(manifest, "name").next()?;
    if NOT_GAMES.iter().any(|prefix| name.starts_with(prefix)) {
        return None;
    }
    Some(Game {
        store: STEAM.to_owned(),
        id: id.to_string(),
        name,
        ..Default::default()
    })
}

/// The values of `key` in one of Valve's text files, whose lines read `"key"  "value"`.
// ponytail: splits on quotes, so a value holding an escaped quote is cut short there.
// A real tokenizer when a game's name needs it.
fn vdf_values<'a>(text: &'a str, key: &'a str) -> impl Iterator<Item = String> + 'a {
    text.lines().filter_map(move |line| {
        let mut parts = line.split('"');
        if !parts.nth(1)?.eq_ignore_ascii_case(key) {
            return None;
        }
        // Skips the space between the two, and undoes the doubling of a Windows path's backslashes.
        Some(parts.nth(1)?.replace("\\\\", "\\"))
    })
}

// Depending on its version, Steam keeps a file as `<id>_<file>`, `<id>/<file>` or `<id>/<hash>/<file>`.
fn cover_path(root: &Path, id: &str) -> Option<PathBuf> {
    let cache = root.join("appcache/librarycache");
    let own_dir = cache.join(id);
    let hash_dirs = fs::read_dir(&own_dir)
        .into_iter()
        .flatten()
        .flatten()
        .map(|entry| entry.path());
    let dirs: Vec<PathBuf> = std::iter::once(own_dir.clone()).chain(hash_dirs).collect();
    COVER_FILES.iter().find_map(|file| {
        std::iter::once(cache.join(format!("{id}_{file}")))
            .chain(dirs.iter().map(|dir| dir.join(file)))
            .find(|path| path.is_file())
    })
}

fn steam_root() -> Option<PathBuf> {
    candidate_roots()
        .into_iter()
        .find(|root| root.join(APPS_DIR).is_dir())
}

#[cfg(windows)]
fn candidate_roots() -> Vec<PathBuf> {
    use winreg::{enums::HKEY_LOCAL_MACHINE, RegKey};
    // Steam is a 32-bit program, so a 64-bit Windows keeps its key under WOW6432Node.
    [
        "SOFTWARE\\WOW6432Node\\Valve\\Steam",
        "SOFTWARE\\Valve\\Steam",
    ]
    .iter()
    .filter_map(|key| {
        let key = RegKey::predef(HKEY_LOCAL_MACHINE).open_subkey(key).ok()?;
        key.get_value::<String, _>("InstallPath").ok()
    })
    .map(PathBuf::from)
    .collect()
}

#[cfg(not(windows))]
fn candidate_roots() -> Vec<PathBuf> {
    // ponytail: the native client only. Flatpak and Snap keep Steam elsewhere and start it another way.
    let Some(home) = crate::platform::get_active_user_home() else {
        return Vec::new();
    };
    vec![home.join(".steam/steam"), home.join(".local/share/Steam")]
}

fn start_steam(root: &Path, app_id: &str) -> ResultType<()> {
    spawn_steam(root, vec!["-applaunch", app_id])
}

#[cfg(windows)]
fn spawn_steam(root: &Path, args: Vec<&str>) -> ResultType<()> {
    // An installed server runs as SYSTEM. This starts Steam as the user signed in to its session.
    let steam = root.join("steam.exe");
    crate::platform::run_exe_in_cur_session(&steam.to_string_lossy(), args, true)?;
    Ok(())
}

#[cfg(not(windows))]
fn spawn_steam(_root: &Path, args: Vec<&str>) -> ResultType<()> {
    // At the login screen the server runs as root, and nobody is there to play.
    if crate::platform::is_root() {
        bail!("No user is signed in");
    }
    let mut steam = std::process::Command::new("steam").args(args).spawn()?;
    // Reaps the launcher, which ends once a running Steam has the request.
    std::thread::spawn(move || steam.wait());
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    // Steam's own folder with a cover in the flat layout, and a second library whose game has a
    // cover in the hashed layout. Two manifests are not games: a Steam tool and a broken file.
    fn steam_folder(test: &str) -> PathBuf {
        let root = std::env::temp_dir().join(format!("game-library-{test}-{}", std::process::id()));
        let second = root.join("second library");
        let index = format!(
            "\"0\"\n{{\n\t\"path\"\t\t\"{}\"\n}}\n\"1\"\n{{\n\t\"path\"\t\t\"{}\"\n}}\n",
            root.display(),
            second.display()
        );
        let manifest =
            |id: &str, name: &str| format!("\"appid\"\t\t\"{id}\"\n\"name\"\t\t\"{name}\"\n");
        let tool = manifest("228980", "Steamworks Common Redistributables");
        let files = [
            (root.join("steamapps/libraryfolders.vdf"), index),
            (
                root.join("steamapps/appmanifest_730.acf"),
                manifest("730", "Counter-Strike 2"),
            ),
            (root.join("steamapps/appmanifest_228980.acf"), tool),
            (
                second.join("steamapps/appmanifest_1245620.acf"),
                manifest("1245620", "ELDEN RING"),
            ),
            (
                second.join("steamapps/appmanifest_bad.acf"),
                manifest("not a number", "Broken"),
            ),
            (
                root.join("appcache/librarycache/730_library_600x900.jpg"),
                "flat".to_owned(),
            ),
            (
                root.join("appcache/librarycache/1245620/3f9a/header.jpg"),
                "hashed".to_owned(),
            ),
        ];
        for (path, text) in files {
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, text).unwrap();
        }
        root
    }

    #[test]
    fn lists_the_games_of_every_library_and_finds_their_covers() {
        let root = steam_folder("list");

        let games = steam_games(&root);
        let names: Vec<&str> = games.iter().map(|game| game.name.as_str()).collect();
        assert_eq!(names, ["Counter-Strike 2", "ELDEN RING"]);
        assert_eq!(games[1].id, "1245620");
        let flat = cover_path(&root, "730").unwrap();
        assert!(flat.ends_with("730_library_600x900.jpg"));
        let hashed = cover_path(&root, "1245620").unwrap();
        assert!(hashed.ends_with("3f9a/header.jpg"));
        assert_eq!(cover_path(&root, "999"), None);

        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn starts_only_a_game_it_listed() {
        let root = steam_folder("launch");
        let request = |id: &str| Game {
            store: STEAM.to_owned(),
            id: id.to_owned(),
            ..Default::default()
        };

        assert!(is_listed(&root, &request("730")));
        // On disk, but a Steam tool and not a game.
        assert!(!is_listed(&root, &request("228980")));
        assert!(!is_listed(&root, &request("730 -silent")));
        let other_store = Game {
            store: "epic".to_owned(),
            ..request("730")
        };
        assert!(!is_listed(&root, &other_store));

        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn reads_a_windows_path_with_single_backslashes() {
        let line = "\t\t\"path\"\t\t\"D:\\\\Steam Library\"";
        let path = vdf_values(line, "path").next().unwrap();
        assert_eq!(path, "D:\\Steam Library");
    }
}
