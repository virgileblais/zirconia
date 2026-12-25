//! Run with cargo run --release --example benchmark -- 100000
use std::{fs, time::Instant};
use tempfile::tempdir;
use zirconia::vault::{Result, Vault};

fn main() -> Result<()> {
    let count: usize = std::env::args()
        .nth(1)
        .map(|x| x.parse())
        .transpose()?
        .unwrap_or(10_000);
    let dir = tempdir()?;
    let root = dir.path().join("Notes");
    let db = dir.path().join("search.sqlite");
    let now = Instant::now();
    fs::create_dir_all(&root)?;
    for i in 0..count {
        let folder = root.join(format!("Shelf {:04}", i / 250));
        if i % 250 == 0 {
            fs::create_dir(&folder)?;
        }
        let name = format!("Observation {i}.md");
        let status = if i % 3 == 0 { "Draft" } else { "Reviewed" };
        let group = i % 128;
        let note = format!(
            "---\nstatus: {status}\ntags: [fieldwork, series{group}]\n---\n# Observation {i}\n\nField notes on atmospheric scattering, specimen{i}. The sky changes hue as the sun reaches the horizon.\n\nSee [[Observation {}]] and [[Reference]] for background.\n\n- [ ] Record the angle\n- [x] Review measurements\n",
            i.saturating_sub(1)
        );
        fs::write(folder.join(name), note)?;
    }
    println!("Generated {count} short notes in {:?}", now.elapsed());
    let now = Instant::now();
    let vault = Vault::new(&root, &db)?;
    println!(
        "Opened root ({} folders) in {:?}",
        vault.list("")?.len(),
        now.elapsed()
    );
    let now = Instant::now();
    let stats = vault.scan()?;
    assert_eq!(stats.total, count);
    println!(
        "Cold index: {:?}, {} files, {} errors",
        now.elapsed(),
        stats.total,
        stats.failed
    );
    let now = Instant::now();
    let stats = vault.scan()?;
    assert_eq!(stats.indexed, 0);
    println!(
        "Unchanged scan: {:?}, {} files reindexed",
        now.elapsed(),
        stats.indexed
    );
    let unique = format!("specimen{}", count.saturating_sub(1));
    // The link popover requests five destinations plus the current file.
    // Include a common prefix, an exact name, and a mid-word match.
    for query in ["", "ob", "Observation 3050", "vation 1234"] {
        let mut samples = vec![];
        for _ in 0..11 {
            let now = Instant::now();
            let matches = vault.search(query, true, 6)?;
            samples.push(now.elapsed());
            if count >= 100_000 {
                assert_eq!(matches.len(), 6);
                if query == "Observation 3050" {
                    assert!(matches[0].path.ends_with("/Observation 3050.md"));
                }
            }
        }
        samples.sort_unstable();
        println!(
            "Link lookup {query:?}: median {:?}, slowest {:?}",
            samples[5], samples[10]
        );
    }
    for query in [
        unique.as_str(),
        "Observation 3050",
        "atmospheric scattering",
        "\"atmospheric scattering\"",
        "scattering AND NOT aurora",
        "after:01-01-2020 AND (scattering OR quartz)",
        "before:01-01-2000",
        "tag:series12",
        "property:status=Draft",
        "no such word",
    ] {
        let mut samples = vec![];
        let mut results = 0;
        for _ in 0..11 {
            let now = Instant::now();
            results = vault.search(query, false, 60)?.len();
            samples.push(now.elapsed());
        }
        match query {
            value if value == unique && count > 0 => assert_eq!(results, 1),
            "no such word" => assert_eq!(results, 0),
            "tag:series12" if count >= 10000 => assert_eq!(results, 60),
            "property:status=Draft" if count >= 180 => assert_eq!(results, 60),
            _ => (),
        }
        samples.sort_unstable();
        println!(
            "Search {query:?} ({results} results): median {:?}, slowest {:?}",
            samples[5], samples[10]
        );
    }
    let now = Instant::now();
    let path = "Shelf 0000/Observation 0.md";
    fs::write(root.join(path), "A changed file with a new heading")?;
    vault.refresh(&[path.to_string()])?;
    println!(
        "Single file refresh: {:?}, index {} MiB",
        now.elapsed(),
        db.metadata()?.len() / 1024 / 1024
    );
    drop(vault);
    dir.close()?;
    Ok(())
}
