//! Triangulate local OBJ and STL files into packed vertices for Metal.
use std::path::Path;
type Vec3 = [f32; 3];
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct Vertex {
    pub position: Vec3,
    normal: Vec3,
}

const MAX_TRIANGLES: usize = 2_000_000;
fn diff(a: Vec3, b: Vec3) -> Vec3 {
    [a[0] - b[0], a[1] - b[1], a[2] - b[2]]
}
fn length(a: Vec3) -> f32 {
    a[0].hypot(a[1]).hypot(a[2])
}
fn triangle(out: &mut Vec<Vertex>, a: Vec3, b: Vec3, c: Vec3) -> Result<(), String> {
    if out.len() >= MAX_TRIANGLES * 3 {
        return Err("This model exceeds two million triangles.".into());
    }
    if [a, b, c]
        .into_iter()
        .flatten()
        .any(|x| !x.is_finite() || x.abs() > 1e17)
    {
        return Err("Invalid model coordinates".into());
    }
    let u = diff(b, a);
    let v = diff(c, a);
    let cross = [
        u[1] * v[2] - u[2] * v[1],
        u[2] * v[0] - u[0] * v[2],
        u[0] * v[1] - u[1] * v[0],
    ];
    let scale = length(cross);
    if scale > 0.0 {
        let normal = cross.map(|n| n / scale);
        out.extend([a, b, c].map(|position| Vertex { position, normal }));
    }
    Ok(())
}

fn coords<'a>(mut parts: impl Iterator<Item = &'a str>) -> Result<Vec3, String> {
    let mut v = [0.; 3];
    for n in &mut v {
        *n = parts
            .next()
            .and_then(|s| s.parse().ok())
            .ok_or("Missing vertex data")?;
    }
    Ok(v)
}

fn text_model(text: &str, obj: bool, output: &mut Vec<Vertex>) -> Result<(), String> {
    let mut points = vec![];
    for line in text.lines() {
        let mut parts = line
            .split('#')
            .next()
            .unwrap_or("")
            .split_ascii_whitespace();
        match parts.next() {
            Some("v") if obj => {
                if points.len() > MAX_TRIANGLES * 3 {
                    return Err("Too many vertices".into());
                }
                points.push(coords(parts)?);
            }
            Some("f") if obj => {
                let mut face = parts.map(|p| {
                    let idx = p.split('/').next()?.parse::<isize>().ok()?;
                    let index = if idx < 0 {
                        points.len().checked_add_signed(idx)?
                    } else {
                        (idx as usize).checked_sub(1)?
                    };
                    points.get(index).copied()
                });
                let a = face.next().flatten().ok_or("Missing OBJ vertex")?;
                let mut b = face.next().flatten().ok_or("Missing OBJ vertex")?;
                for p in face {
                    let c = p.ok_or("Invalid OBJ vertex index")?;
                    triangle(output, a, b, c)?;
                    b = c;
                }
            }
            Some("vertex") if !obj => {
                points.push(coords(parts)?);
                if points.len() == 3 {
                    triangle(output, points[0], points[1], points[2])?;
                    points.clear();
                }
            }
            _ => (),
        }
    }
    Ok(())
}

fn parse(data: &[u8], obj: bool) -> Result<Vec<Vertex>, String> {
    let mut v = vec![];
    let count = data
        .get(80..84)
        .map(|s| u32::from_le_bytes(s.try_into().unwrap()) as usize)
        .unwrap_or(0);
    if !obj && count > 0 && count <= MAX_TRIANGLES && data.len() >= 84 + 50 * count {
        v.reserve(3 * count);
        for record in data[84..].as_chunks::<50>().0.iter().take(count) {
            let read = |n: usize| f32::from_le_bytes(record[n..n + 4].try_into().unwrap());
            let p = |i| [read(i), read(i + 4), read(i + 8)];
            triangle(&mut v, p(12), p(24), p(36))?;
        }
    } else {
        text_model(
            std::str::from_utf8(data).map_err(|_| "Invalid or oversized model")?,
            obj,
            &mut v,
        )?;
    }
    if v.is_empty() {
        return Err("No triangles found".into());
    }
    let (mut min, mut max) = (v[0].position, v[0].position);
    for vertex in &v {
        for i in 0..3 {
            min[i] = min[i].min(vertex.position[i]);
            max[i] = max[i].max(vertex.position[i]);
        }
    }
    let center = std::array::from_fn(|i| (min[i] + max[i]) * 0.5);
    let scale = v
        .iter()
        .map(|vert| length(diff(vert.position, center)))
        .fold(0.0, f32::max);
    if scale == 0.0 {
        return Err("The model has zero size".into());
    }
    for vertex in &mut v {
        vertex.position = diff(vertex.position, center).map(|n| n / scale);
    }
    Ok(v)
}

pub fn load(path: &Path) -> Result<Vec<Vertex>, String> {
    let file = std::fs::metadata(path).map_err(|e| e.to_string())?;
    if !file.is_file() || file.len() > 256 * 1024 * 1024 {
        return Err("Select a model under 256 MiB.".into());
    }
    let bytes = std::fs::read(path).map_err(|e| e.to_string())?;
    parse(
        &bytes,
        path.extension()
            .is_some_and(|s| s.eq_ignore_ascii_case("obj")),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn obj_and_stl() {
        let points = parse(b"v 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\nf -4 -3 -2 -1", true).unwrap();
        assert_eq!(points.len(), 6);
        assert!((length(points[0].position) - 1.0).abs() < 1e-5);
        assert!(parse(b"f 200 2 3", true).is_err());
        assert_eq!(
            parse(
                b"solid\nvertex 0 0 0\nvertex 0 1 0\nvertex 1 1 0\nendsolid",
                false
            )
            .unwrap()
            .len(),
            3
        );
        let mut binary = vec![0u8; 134];
        binary[80] = 1;
        binary[108..112].copy_from_slice(&1.0f32.to_le_bytes());
        binary[124..128].copy_from_slice(&1.0f32.to_le_bytes());
        assert_eq!(parse(&binary, false).unwrap().len(), 3);
    }
}
