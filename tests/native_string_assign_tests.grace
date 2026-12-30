use std.str
use std.collections.{Dict}

fn padded_suffix(n: i64) -> str {
    var text = "hi"
    text += str.from_i64(n).pad_left(2, "0")
    text
}

fn append_exponent(mut text: str, n: i64) {
    text += if n < 0 { "e-" } else { "e+" }
    text += str.from_i64(if n < 0 { -n } else { n }).pad_left(2, "0")
}

test "string compound addition concatenates method results and conditional suffixes" {
    assert padded_suffix(1) == "hi01"
    assert padded_suffix(123) == "hi123"
    var text = "1.24"
    append_exponent(mut text, 1)
    assert text == "1.24e+01"
    var neg = "7"
    append_exponent(mut neg, -5)
    assert neg == "7e-05"
    assert "[" + "x".pad_right(3, ".") + "]" == "[x..]"
    assert "7".pad_left(2, "0").pad_right(4, "_") == "07__"
}

struct PaddedLabel { value: str }

impl PaddedLabel {
    fn pad_left(self) -> i64 { self.value.len() }
}

test "compound additions respect field and indexed string ownership and custom return types" {
    var label = PaddedLabel { value: "item" }
    label.value += "1".pad_left(2, "0")
    assert label.value == "item01"
    var count = 1
    count += label.pad_left()
    assert count == 7
    var list = StrVec.new()
    list.push("item")
    list[0] += "x".pad_right(2, "!")
    assert list[0] == "itemx!"
    var dict = Dict.new()
    dict["name"] = "id"
    dict["name"] += str.from_i64(9).pad_left(3, "0")
    assert dict["name"] == "id009"
}
