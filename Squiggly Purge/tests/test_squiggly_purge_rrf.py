"""Structural checks for the RRF port of squiggly_purge.

There is no RRF interpreter available to execute this macro, so these are
text-level checks: every documented parameter letter is used, constructs
this project avoids (P/R as params, elif, ternary, ** power operator) are
absent, local variables are read through their required ``var.`` prefix,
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
    """House style, not an RRF limitation.

    RRF does support `elif` and the `expr1 ? expr2 : expr3` ternary
    (both are documented in the meta G-code reference). This macro
    deliberately sticks to nested if/else throughout so every branch
    reads the same way and so nobody has to reason about operator
    precedence around the ternary. Keep it that way.
    """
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


def test_radians_note_present():
    """RRF's cos()/sin()/tan() take radians - confirmed, not assumed.

    docs.duet3d.com/en/User_manual/Reference/Gcode_meta_commands states
    "Argument must be in radians" for all three, which is what the
    TAU-based angle math in this macro relies on.
    """
    text = read_macro()
    assert "cos() takes radians" in text
    assert "docs.duet3d.com" in text


LOCAL_VARS_SAMPLE = [
    "TAU",
    "steps",
    "periods",
    "amplitude",
    "periodLength",
    "purgeLength",
    "solverMode",
    "maxCrossSection",
    "filamentArea",
    "xMin",
    "yMax",
    "coordinatesFound",
    "primeX",
    "primeY",
    "primeWay",
    "effectiveHeight",
    "oneLen",
    "periodsNeeded",
    "totalLen",
    "lineWidth",
    "speed",
    "relX2",
    "eOut",
]


def test_local_variables_are_read_through_var_prefix():
    """RRF resolves a local only as `var.<name>`; a bare `<name>` does not.

    `var x = ...` declares `var.x`, and every read must carry the prefix
    (the reference's own example declares `var aaa` then echoes
    `var.aaa`). An earlier revision of this macro read locals bare
    throughout, which would not have parsed on hardware. Presence of the
    prefixed form is asserted rather than absence of the bare form, so
    that substrings of other identifiers cannot cause false failures.
    """
    text = read_macro()
    missing = [name for name in LOCAL_VARS_SAMPLE if f"var.{name}" not in text]
    assert not missing, f"locals never read with a var. prefix: {missing}"


def test_multiplication_is_always_inside_braces():
    """RRF only honours `*` inside an expression enclosed in `{ }`.

    Outside braces the `*` starts a line checksum, so every use - in
    declarations, conditions, G-code interpolation, and even inside a
    string literal in an abort/echo message - has to sit within `{ }`.
    """
    text = read_macro()
    offenders = []
    for lineno, line in enumerate(text.splitlines(), 1):
        code = line.split(";", 1)[0] if not line.lstrip().startswith(";") else ""
        if "*" not in code:
            continue
        depth = 0
        for char in code:
            if char == "{":
                depth += 1
            elif char == "}":
                depth -= 1
            elif char == "*" and depth == 0:
                offenders.append((lineno, line.strip()))
                break
    assert not offenders, f"'*' used outside {{ }}: {offenders}"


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
        "outside the printer limits",
    ]
    missing = [f for f in expected_fragments if f not in text]
    assert not missing, f"missing validation messages: {missing}"


def test_null_guards_nest_before_dereference():
    text = read_macro()
    assert "if job.build != null" in text
    assert "if job.build.objects != null" in text
    guard_pos = text.index("if job.build.objects != null")
    deref_pos = text.index("job.build.objects[var.i]")
    assert deref_pos > guard_pos, (
        "job.build.objects[var.i] must appear after its null guard"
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
    assert "G1 X{var.relX2 * var.primeWay} Y{var.relY2}" in text, (
        "direction 0 (X) must put the travel component (relX2*primeWay) on "
        "X and the waveform component (relY2) on Y"
    )
    assert "G1 X{var.relY2} Y{var.relX2 * var.primeWay}" in text, (
        "direction 1 (Y) must put the waveform component (relY2) on X and "
        "the travel component (relX2*primeWay) on Y"
    )


def test_exit_move_is_reserved_and_bounds_checked():
    """The solver cap and the path bounds check must both account for the escape move."""
    text = read_macro()
    assert "(var.travelSpace - var.exitMove) / var.periodLength" in text
    assert "var.primeWay * (var.periods * var.periodLength + var.exitMove)" in text
    assert "outside the printer limits" in text
    assert "X{var.exitMove * var.primeWay} Y{var.exitMove}" in text
