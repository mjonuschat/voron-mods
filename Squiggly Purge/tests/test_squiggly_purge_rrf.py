"""Structural checks for the RRF port of squiggly_purge.

There is no RRF interpreter available to execute this macro, so these are
text-level checks: every documented parameter letter is used, forbidden
constructs (P/R as params, elif, ternary, ** power operator) are absent,
and every abort/validation message from the design spec is present.
This does not prove the macro runs correctly on real RRF hardware - see
the manual smoke-test checklist in README.md for that.
"""
import pathlib
import re

MACRO_PATH = (
    pathlib.Path(__file__).resolve().parent.parent / "Macro" / "squiggly_purge.g"
)

PARAM_LETTERS = list("STALUFHQWEDMJXYVIKBC")


def read_macro():
    return MACRO_PATH.read_text()


def test_macro_file_exists():
    assert MACRO_PATH.exists()


def test_every_documented_letter_is_used():
    text = read_macro()
    missing = [
        letter for letter in PARAM_LETTERS if f"param.{letter}" not in text
    ]
    assert not missing, f"letters never referenced: {missing}"


def test_p_and_r_never_used_as_parameters():
    text = read_macro()
    assert not re.search(r"param\.[PR]\b", text)


def test_no_elif_or_ternary():
    text = read_macro()
    assert "elif" not in text
    assert not re.search(r"\bif\b.*\bthen\b", text)


def test_no_power_operator_for_squaring():
    text = read_macro()
    code_lines = [
        line for line in text.splitlines()
        if not line.strip().startswith(";")
    ]
    code_text = "\n".join(code_lines)
    assert "**" not in code_text
    assert not re.search(r"\^2\b", code_text)


def test_radians_caveat_present():
    text = read_macro()
    assert "cos() takes radians" in text or "assumes RRF's cos()" in text


def test_expected_abort_messages_present():
    text = read_macro()
    expected_fragments = [
        "STEPS (S)",
        "PERIODS (T)",
        "SQUISH_FACTOR (Q)",
        "LINE_WIDTH (W)",
        "AMPLITUDE (A)",
        "LINE_DIRECTION (D)",
        "LINE_HEIGHT (H)",
        "PERIOD_LENGTH (L)",
        "PURGE_LENGTH (U)",
        "FLOWRATE (F)",
        "MAX_CROSS_SECTION (C)",
        "filament diameter",
        "STEPS * PERIODS",
        "SIZE (B)",
    ]
    missing = [f for f in expected_fragments if f not in text]
    assert not missing, f"missing validation messages: {missing}"


def test_null_guards_nest_before_dereference():
    text = read_macro()
    assert "if job.build != null" in text
    assert "if job.build.objects != null" in text
    guard_pos = text.index("if job.build.objects != null")
    deref_pos = text.index("job.build.objects[i]")
    assert deref_pos > guard_pos, (
        "job.build.objects[i] must appear after its null guard"
    )


def test_max_cross_section_default_is_five():
    text = read_macro()
    assert "var maxCrossSection = 5.0" in text


def test_direction_specific_emission_axis_mapping():
    """Verified empirically against the Klipper source via tests/harness.py
    (LINE_DIRECTION=X and =Y, STEPS=4 PERIODS=1, inspecting emitted G1
    lines): the travel axis always carries the small constant per-step
    increment (period_length/steps) scaled by the ±1 direction sign, and
    the *other* axis carries the larger cosine-driven waveform offset,
    unscaled. Direction 0 (X): travel on X, waveform on Y. Direction 1
    (Y): waveform on X, travel on Y. Getting this backwards silently
    produces a line that travels in the wrong axis - this is the single
    highest-value assertion in this test file.
    """
    text = read_macro()
    assert "G1 X{relX2 * primeWay} Y{relY2}" in text, (
        "direction 0 (X) must put the travel component (relX2*primeWay) on "
        "X and the waveform component (relY2) on Y"
    )
    assert "G1 X{relY2} Y{relX2 * primeWay}" in text, (
        "direction 1 (Y) must put the waveform component (relY2) on X and "
        "the travel component (relX2*primeWay) on Y"
    )
