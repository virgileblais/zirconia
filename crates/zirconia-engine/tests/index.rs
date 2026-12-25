use std::{fs, sync::Arc, thread};
use tempfile::tempdir;
use zirconia::vault::{Result, Vault};

#[test]
fn large_frequent_matches_keep_short_previews_and_late_hits() -> Result<()> {
    let dir = tempdir()?;
    let root = dir.path().join("Notes");
    fs::create_dir(&root)?;
    let text = format!(
        "{}{} Deep Ωcean\n{}",
        "alpha ".repeat(80_000),
        "🌊".repeat(80),
        "z".repeat(256)
    );
    fs::write(root.join("Report.txt"), text)?;
    let vault = Vault::new(&root, &dir.path().join("search.sqlite"))?;
    vault.scan()?;
    for term in ["a", "α OR deep", "deep", "ωce", "\"deep ωcean\""] {
        let entries = vault.search(term, false, 150)?;
        assert_eq!(entries.len(), 1, "{term}");
        let hit = &entries[0];
        assert_eq!(hit.path, "Report.txt");
        assert!(hit.snippet.chars().count() <= 196);
        assert!(!hit.snippet.contains(['\n', '\u{1}', '\u{2}']));
        if term == "a" {
            assert!(hit.snippet.starts_with("alpha "));
        } else {
            assert!(hit.snippet.contains("Deep Ωcean"), "{term}");
        }
        if term.starts_with('"') {
            assert_eq!(hit.target.to_lowercase(), "deep ωcean");
        }
    }
    assert!(vault.search("deep", true, 150)?.is_empty());
    assert_eq!(vault.search("report txt", true, 150)?[0].snippet, "");
    Ok(())
}

#[test]
fn quoted_unicode_keeps_accents_and_punctuation() -> Result<()> {
    let dir = tempdir()?;
    let root = dir.path().join("Notes");
    fs::create_dir(&root)?;
    for (name, text) in [
        ("One.md", "CAFÉ CRÈME and tea"),
        ("Two.md", "CAFE CREME"),
        ("Three.md", "café-crème"),
        ("Four.md", "café - crème"),
    ] {
        fs::write(root.join(name), text)?;
    }
    let vault = Vault::new(&root, &dir.path().join("search.sqlite"))?;
    vault.scan()?;
    for (query, expected) in [
        ("\"café crème\"", "One.md"),
        ("\"cafe creme\"", "Two.md"),
        ("\"CAFÉ-CRÈME\"", "Three.md"),
        ("\"café - crème\"", "Four.md"),
    ] {
        let matches = vault.search(query, false, 50)?;
        assert_eq!(matches.len(), 1, "{query} returned {matches:?}");
        assert_eq!(matches[0].path, expected);
    }
    assert_eq!(vault.search(r#"NOT "café crème""#, false, 50)?.len(), 3);
    Ok(())
}

#[test]
fn boolean_phrases_and_local_modified_dates() -> Result<()> {
    let dir = tempdir()?;
    let root = dir.path().join("Notes");
    fs::create_dir(&root)?;
    let dates = rusqlite::Connection::open_in_memory()?;
    for (name, content, date) in [
        ("A.md", "This is red glass. #light", "2024-02-28 23:59:59"),
        ("B.md", "Green or red cut glass", "2024-02-29 00:00:00"),
        ("C.md", "Green jade. #light", "2024-02-29 23:59:59"),
        ("D.md", "Sapphire and red-glass", "2024-03-01 00:00:00"),
        ("E.md", "Blue AND orange", "2024-03-01 00:00:01"),
    ] {
        let path = root.join(name);
        fs::write(&path, content)?;
        let seconds: u64 =
            dates.query_row("SELECT unixepoch(?1,'utc')", [date], |row| row.get(0))?;
        fs::File::options()
            .write(true)
            .open(path)?
            .set_modified(std::time::UNIX_EPOCH + std::time::Duration::from_secs(seconds))?;
    }
    let vault = Vault::new(&root, &dir.path().join("search.sqlite"))?;
    vault.scan()?;
    let found = |query: &str| -> Result<String> {
        let mut paths: Vec<_> = vault
            .search(query, false, 50)?
            .into_iter()
            .map(|entry| entry.path)
            .collect();
        paths.sort();
        Ok(paths.iter().filter_map(|s| s.chars().next()).collect())
    };
    assert_eq!(found("red AND glass")?, "ABD");
    assert_eq!(found("red OR green AND NOT jade")?, "ABD");
    assert_eq!(found("(red OR green) AND NOT glass")?, "C");
    assert_eq!(found("NOT (red OR green)")?, "E");
    assert_eq!(found("green NOT #light")?, "B");
    assert_eq!(found("\"red glass\"")?, "A");
    assert_eq!(found("“red glass”")?, "A");
    assert_eq!(found("\"red-glass\"")?, "D");
    assert_eq!(found("\"AND\"")?, "DE");
    assert_eq!(found("\"red cu\"")?, "");
    assert_eq!(found("before:02-29-2024")?, "A");
    assert_eq!(found("after:02-29-2024")?, "DE");
    assert_eq!(found("after:02-28-2024 before:03-01-2024")?, "BC");
    assert_eq!(found("after:02-29-2024 AND (sapphire OR #light)")?, "D");
    assert_eq!(found("((green OR red) NOT jade) before:03-01-2024")?, "AB");
    assert_eq!(found("\"missing\" OR \"red glass\"")?, "A");
    let hit = &vault.search("green AND jade", false, 10)?[0];
    assert_eq!(hit.target, "Green");
    assert!(hit.snippet.contains("Green jade") && !hit.snippet.contains('\u{1}'));
    for bad in [
        "before:02-29-2025",
        "after:03-04-25",
        "before:12-31-0000",
        "after:αα-22-44",
        "red OR",
        "NOT",
        "(red OR jade",
        "\"missing",
    ] {
        assert!(found(bad).is_err(), "{bad}");
    }
    Ok(())
}

#[test]
fn indexing_publishes_complete_searchable_batches() -> Result<()> {
    let dir = tempdir()?;
    let root = dir.path().join("Notes");
    fs::create_dir(&root)?;
    for i in 0..1_200 {
        fs::write(
            root.join(format!("card {i}.md")),
            format!("# Card {i}\n\nshared quartzite {i} [[Destination]]"),
        )?;
    }
    fs::write(root.join("Destination.md"), "Backlinks go here.")?;
    let vault = Arc::new(Vault::new(&root, &dir.path().join("cache.sqlite"))?);
    let writer = Arc::clone(&vault);
    let scan = thread::spawn(move || writer.scan());
    let mut snapshots = 0;
    while !scan.is_finished() {
        for entry in vault.search("quartzite", false, 10)? {
            assert!(entry.path.ends_with(".md"));
            assert!(entry.snippet.contains("quartzite"));
        }
        snapshots += 1;
        thread::yield_now();
    }
    let end = scan.join().expect("index thread panicked")?;
    assert_eq!(end.failed, 0);
    assert_eq!(end.total, 1201);
    assert!(snapshots > 0);
    assert_eq!(vault.backlinks("Destination.md")?.len(), 200);
    assert_eq!(vault.scan()?.indexed, 0);
    Ok(())
}

#[test]
fn cancellation_preserves_the_last_inventory() -> Result<()> {
    let dir = tempdir()?;
    let root = dir.path().join("Notes");
    let db = dir.path().join("index.sqlite");
    fs::create_dir(&root)?;
    fs::write(root.join("Note.md"), "euhedral")?;
    let vault = Vault::new(&root, &db)?;
    vault.scan()?;
    fs::remove_file(root.join("Note.md"))?;
    vault.cancel();
    vault.scan()?;
    assert_eq!(vault.search("euhedral", false, 1)?.len(), 1);
    drop(vault);
    let fresh = Vault::new(&root, &db)?;
    assert_eq!(fresh.scan()?.total, 0);
    Ok(())
}

#[cfg(unix)]
#[test]
fn leaves_placeholders_and_links_outside_the_vault_alone() -> Result<()> {
    let dir = tempdir()?;
    let root = dir.path().join("Notes");
    fs::create_dir_all(root.join("nested"))?;
    fs::write(dir.path().join("secret.md"), "externaldata")?;
    std::os::unix::fs::symlink(dir.path().join("secret.md"), root.join("shortcut.md"))?;
    std::os::unix::fs::symlink(dir.path(), root.join("loop"))?;
    fs::write(root.join("nested").join("café.md"), "inside")?;
    fs::write(root.join("nested").join(".draft.md.icloud"), "placeholder")?;
    let vault = Vault::new(&root, &dir.path().join("index.sqlite"))?;
    assert_eq!(vault.scan()?.total, 1);
    assert!(vault.search("externaldata", false, 1)?.is_empty());
    assert!(vault.resolve("nested/café.md", "../shortcut.md")?.is_none());
    assert!(vault.list("loop").is_err());
    assert!(vault.list("nested/../..").is_err());
    Ok(())
}

#[test]
fn tag_and_property_search_follows_the_source() -> Result<()> {
    let dir = tempdir()?;
    let root = dir.path().join("Notes");
    fs::create_dir(&root)?;
    let file = root.join("Notes.md");
    fs::write(
        &file,
        "---\nstatus: \"In progress\"\ntags: [Light, 'Labs']\n---\n# A note\n\n#Light and #blue/sky with \u{60}#inlinecode\u{60}\n\n~~~js\n#ignored [[Excluded]]\n~~~\n\n[[Example]]",
    )?;
    fs::write(
        root.join("Another.mdx"),
        "---\ntags:\n  - design\n  - Labs\nstatus: Done\n---\nA different note. #déjà-vu\n",
    )?;
    fs::write(
        root.join("Example.md"),
        "Example without tags. Light, Labs, design and status.",
    )?;
    fs::write(root.join("Plain.txt"), "#Light\nstatus: In progress\n")?;
    let vault = Vault::new(&root, &dir.path().join("cache.sqlite"))?;
    vault.scan()?;
    let search = |query: &str| vault.search(query, false, 100);
    assert_eq!(search("#light")?.len(), 1);
    assert_eq!(search("tag:LABS")?.len(), 2);
    assert_eq!(search("#blue/sky")?.len(), 1);
    assert_eq!(search("#déjà-vu")?.len(), 1);
    assert!(search("#inlinecode")?.is_empty());
    assert!(search("tag:ignored")?.is_empty());
    assert_eq!(search("property:status")?.len(), 2);
    let filtered = search("property:Status=in progress")?;
    assert_eq!(filtered.len(), 1);
    assert_eq!(filtered[0].path, "Notes.md");
    assert_eq!(vault.backlinks("Example.md")?.len(), 1);
    fs::write(&file, "---\nstatus: Closed\n---\n#updated")?;
    vault.refresh(&["Notes.md".into()])?;
    assert!(search("tag:light")?.is_empty());
    assert!(search("property:status=in progress")?.is_empty());
    assert_eq!(search("property:status=closed")?.len(), 1);
    assert_eq!(search("#updated")?.len(), 1);
    fs::remove_file(file)?;
    vault.refresh(&["Notes.md".into()])?;
    assert!(search("property:status=closed")?.is_empty());
    assert_eq!(search("property:status")?.len(), 1);
    Ok(())
}
