use serde::Serializer;

// JSON.stringify and the Grace database writers omit a trailing .0.
// Keep all fractional values as f64 so they still round-trip exactly.
pub fn serialize_score<S: Serializer>(score: &f64, serializer: S) -> Result<S::Ok, S::Error> {
    if score.fract() == 0.0 {
        serializer.serialize_i64(*score as i64)
    } else {
        serializer.serialize_f64(*score)
    }
}
