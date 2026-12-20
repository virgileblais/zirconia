use std::{fs, sync::Arc, thread};
use tempfile::tempdir;
use zirconia::vault::{Result, Vault};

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
