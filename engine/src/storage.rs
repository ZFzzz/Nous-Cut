// SPDX-License-Identifier: AGPL-3.0-or-later
//! Match the native shell's model directory exactly, including its case.

use std::io;
use std::path::Path;

use concat_api::AppDirs;

pub(crate) fn app_dirs(root: &Path) -> io::Result<AppDirs> {
    let data = root.join("Models");
    // Looking up `models` can resolve to `Models` on Apple filesystems, while
    // the iOS sandbox can still reject creating children through that alias.
    // Inspect the directory entries so a case alias is never merged into itself.
    let mut legacy = None;
    let mut current = false;
    for entry in std::fs::read_dir(root)? {
        let entry = entry?;
        if entry.file_name() == "models" {
            legacy = Some(entry.path());
        } else if entry.file_name() == "Models" {
            current = true;
        }
    }
    if let Some(legacy) = legacy {
        if current {
            merge_cache(&legacy, &data)?;
        } else {
            std::fs::rename(legacy, &data)?;
        }
    }
    std::fs::create_dir_all(&data)?;
    let nested = data.join("Models");
    if nested.is_dir() {
        merge_cache(&nested, &data)?;
    }
    Ok(AppDirs {
        config: root.join("config"),
        data,
    })
}

/// Move missing cache entries without overwriting a model already in use.
/// Conflicting legacy files stay available in their original directory.
fn merge_cache(source: &Path, target: &Path) -> io::Result<()> {
    std::fs::create_dir_all(target)?;
    for entry in std::fs::read_dir(source)? {
        let entry = entry?;
        let destination = target.join(entry.file_name());
        if !destination.try_exists()? {
            std::fs::rename(entry.path(), destination)?;
        } else if entry.file_type()?.is_dir() && destination.is_dir() {
            merge_cache(&entry.path(), &destination)?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn adopts_legacy_case_and_nested_models_without_overwriting_cache() {
        let root = tempfile::tempdir().unwrap();
        let old = root.path().join("models");
        std::fs::create_dir_all(old.join("whisper-models")).unwrap();
        std::fs::write(old.join("whisper-models/ggml-tiny.bin"), b"existing").unwrap();
        let dirs = app_dirs(root.path()).unwrap();
        assert_eq!(dirs.data, root.path().join("Models"));
        assert!(
            std::fs::read_dir(root.path())
                .unwrap()
                .any(|entry| { entry.unwrap().file_name() == "Models" })
        );
        assert_eq!(
            std::fs::read(dirs.data.join("whisper-models/ggml-tiny.bin")).unwrap(),
            b"existing"
        );

        let nested = dirs.data.join("Models");
        std::fs::create_dir_all(nested.join("whisper-models")).unwrap();
        std::fs::write(nested.join("whisper-models/ggml-tiny.bin"), b"older").unwrap();
        std::fs::write(nested.join("whisper-models/ggml-small.bin"), b"small").unwrap();
        std::fs::create_dir_all(nested.join("tts-models/voices")).unwrap();
        std::fs::write(nested.join("tts-models/voices/speaker.wav"), b"voice").unwrap();
        app_dirs(root.path()).unwrap();
        app_dirs(root.path()).unwrap();
        assert_eq!(
            std::fs::read(dirs.data.join("whisper-models/ggml-tiny.bin")).unwrap(),
            b"existing"
        );
        assert_eq!(
            std::fs::read(dirs.data.join("whisper-models/ggml-small.bin")).unwrap(),
            b"small"
        );
        assert_eq!(
            std::fs::read(dirs.data.join("tts-models/voices/speaker.wav")).unwrap(),
            b"voice"
        );
        assert_eq!(
            std::fs::read(nested.join("whisper-models/ggml-tiny.bin")).unwrap(),
            b"older"
        );
    }
}
