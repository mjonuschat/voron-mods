; Squiggly Purge - RepRapFirmware port (targets RRF 3.5+)
; Draws a sinusoidal purge/prime line before a print. Port of the Klipper
; SQUIGGLY_PURGE macro (see ../Macro/squiggly_purge.cfg in this repo).
;
; Install to your Duet's SD card as 0:/macros/squiggly_purge.g and call it
; by that full path - relative macro path resolution varies across RRF
; versions/installs, so always use the full path:
;
;   M98 P"0:/macros/squiggly_purge.g" B10:10:150:150 T10 A5.0
;
; Parameters (all single uppercase letters; P and R are reserved by RRF
; and cannot be used):
;
; Letter  Klipper equivalent   Meaning                              Default
; S       STEPS                steps per period                    16
; T       PERIODS              number of periods                   10
; A       AMPLITUDE            waveform amplitude, mm               5.0
; L       PERIOD_LENGTH        length of one period, mm             5.0
; U       PURGE_LENGTH         filament length to purge, mm         100.0 (must be > 0)
; F       FLOWRATE             target flow rate, mm^3/s             10.0
; H       LINE_HEIGHT          line height, mm                      0.6
; Q       SQUISH_FACTOR        squish factor, (0,1]                 0.8
; W       LINE_WIDTH           present => solver mode                (no default)
; E       UNRETRACT_LENGTH     pre-purge unretract, mm               5.0
; D       LINE_DIRECTION       0 = X, 1 = Y                          0
; M       LINE_MARGIN          adaptive-mode margin, mm              10.0
; J       ADAPTIVE_MODE        0/1                                   1
; X       ADAPTIVE_X_OFFSET    adaptive mode X offset, mm            0.0
; Y       ADAPTIVE_Y_OFFSET    adaptive mode Y offset, mm            0.0
; V       VERBOSE              0/1                                   1
; I       START_X              fixed/base start X, mm                5.0
; K       START_Y              fixed/base start Y, mm                3.5
; B       SIZE                 explicit bed bounds x0:y0:x1:y1       (no default,
;                                                                    aborts if degenerate)
; C       MAX_CROSS_SECTION    max extrusion cross-section, mm^2     required if W set,
;                                                                    else 5.0
;
; Caveats:
; - MAX_CROSS_SECTION (C) has no RRF-derived source or firmware-enforced
;   cap. The 5.0 mm^2 legacy default is NOT a port of Klipper's per-nozzle
;   fallback (4 x nozzle_diameter squared, e.g. 0.64 mm^2 for a 0.4mm
;   nozzle) and is considerably more permissive. Set C to match your own
;   hotend limits.
; - Adaptive positioning (job.build.objects) is capped at 20 entries on
;   Duet 2, 40 on Duet 3, and is only populated while a job with M486
;   object labels is loaded and active. This macro is meant to run only
;   from a print's start G-code; run any other way, it silently falls
;   back to SIZE/fixed positioning.
; - Computed positions and the waveform path are NOT validated against
;   axis travel limits beyond the amplitude check below. Callers are
;   responsible for sane I/K/L/T/A combinations for their bed size.
; - RRF's cos() takes radians, as do sin() and tan(). Confirmed against
;   docs.duet3d.com/en/User_manual/Reference/Gcode_meta_commands, which
;   matches the TAU-based angles used below and Klipper/Python math.cos.
; - Unlike the Klipper original, which silently falls back to fixed
;   positioning when a slicer sends a dummy 0_0_0_0 SIZE, this port
;   aborts on a degenerate B value (any non-increasing bounds, such as
;   B0:0:0:0). Omit B entirely rather than passing a dummy box.

var TAU = 6.28318

var steps = 16
if exists(param.S)
    set var.steps = param.S

var periods = 10
if exists(param.T)
    set var.periods = param.T

var amplitude = 5.0
if exists(param.A)
    set var.amplitude = param.A

var periodLength = 5.0
if exists(param.L)
    set var.periodLength = param.L

var purgeLength = 100.0
if exists(param.U)
    set var.purgeLength = param.U

var flowrate = 10.0
if exists(param.F)
    set var.flowrate = param.F

var lineHeight = 0.6
if exists(param.H)
    set var.lineHeight = param.H

var squishFactor = 0.8
if exists(param.Q)
    set var.squishFactor = param.Q

var solverMode = exists(param.W)
var lineWidthTarget = 0.0
if var.solverMode
    set var.lineWidthTarget = param.W

var unretractLength = 5.0
if exists(param.E)
    set var.unretractLength = param.E

var direction = 0
if exists(param.D)
    set var.direction = param.D

var margin = 10.0
if exists(param.M)
    set var.margin = param.M

var adaptiveMode = 1
if exists(param.J)
    set var.adaptiveMode = param.J

var adaptiveXOffset = 0.0
if exists(param.X)
    set var.adaptiveXOffset = param.X

var adaptiveYOffset = 0.0
if exists(param.Y)
    set var.adaptiveYOffset = param.Y

var verbose = 1
if exists(param.V)
    set var.verbose = param.V

var startX = 5.0
if exists(param.I)
    set var.startX = param.I

var startY = 3.5
if exists(param.K)
    set var.startY = param.K

var explicitSize = exists(param.B)

var maxCrossSection = 5.0
if var.solverMode
    if exists(param.C)
        set var.maxCrossSection = param.C
    else
        set var.maxCrossSection = 0.0
else
    if exists(param.C)
        set var.maxCrossSection = param.C

; --- Input validation ---
if var.steps < 1
    abort "SQUIGGLY_PURGE: STEPS (S) must be >= 1 (got " ^ var.steps ^ ")"
if var.periods < 1
    abort "SQUIGGLY_PURGE: PERIODS (T) must be >= 1 (got " ^ var.periods ^ ")"
if var.squishFactor <= 0.0
    abort "SQUIGGLY_PURGE: SQUISH_FACTOR (Q) must be above 0 and at most 1 (got " ^ var.squishFactor ^ ")"
if var.squishFactor > 1.0
    abort "SQUIGGLY_PURGE: SQUISH_FACTOR (Q) must be above 0 and at most 1 (got " ^ var.squishFactor ^ ")"
if var.solverMode
    if var.lineWidthTarget <= 0.0
        abort "SQUIGGLY_PURGE: LINE_WIDTH (W) must be greater than 0 (got " ^ var.lineWidthTarget ^ ")"
if var.amplitude < 0.0
    abort "SQUIGGLY_PURGE: AMPLITUDE (A) must be >= 0 (got " ^ var.amplitude ^ ")"
if var.direction == 0
    if var.amplitude > move.axes[1].max - move.axes[1].min
        abort "SQUIGGLY_PURGE: AMPLITUDE (A) of " ^ var.amplitude ^ " exceeds the Y-axis travel span"
if var.direction == 1
    if var.amplitude > move.axes[0].max - move.axes[0].min
        abort "SQUIGGLY_PURGE: AMPLITUDE (A) of " ^ var.amplitude ^ " exceeds the X-axis travel span"
if var.direction != 0
    if var.direction != 1
        abort "SQUIGGLY_PURGE: LINE_DIRECTION (D) must be 0 (X) or 1 (Y), got " ^ var.direction
if var.lineHeight <= 0.0
    abort "SQUIGGLY_PURGE: LINE_HEIGHT (H) must be greater than 0 (got " ^ var.lineHeight ^ ")"
if var.periodLength <= 0.0
    abort "SQUIGGLY_PURGE: PERIOD_LENGTH (L) must be greater than 0 (got " ^ var.periodLength ^ ")"
if var.purgeLength <= 0.0
    abort "SQUIGGLY_PURGE: PURGE_LENGTH (U) must be greater than 0 (got " ^ var.purgeLength ^ ")"
if var.flowrate <= 0.0
    abort "SQUIGGLY_PURGE: FLOWRATE (F) must be greater than 0 (got " ^ var.flowrate ^ ")"
if var.solverMode
    if !exists(param.C)
        abort "SQUIGGLY_PURGE: MAX_CROSS_SECTION (C) is required when LINE_WIDTH (W) is set"
if var.maxCrossSection <= 0.0
    abort "SQUIGGLY_PURGE: MAX_CROSS_SECTION (C) must be greater than 0 (got " ^ var.maxCrossSection ^ ")"

var filamentDiameter = move.extruders[0].filamentDiameter
if var.filamentDiameter <= 0.0
    abort "SQUIGGLY_PURGE: extruder filament diameter must be above 0 (got " ^ var.filamentDiameter ^ ")"
var filamentArea = {pi * (var.filamentDiameter / 2) * (var.filamentDiameter / 2)}

if {var.steps * var.periods} > 2000
    abort {"SQUIGGLY_PURGE: STEPS * PERIODS exceeds the maximum of 2000 (got " ^ var.steps ^ " * " ^ var.periods ^ " = " ^ (var.steps * var.periods) ^ ")"}

if var.explicitSize
    if #param.B != 4
        abort "SQUIGGLY_PURGE: SIZE (B) must have exactly 4 values (x0:y0:x1:y1), got " ^ #param.B
    if param.B[2] <= param.B[0]
        abort "SQUIGGLY_PURGE: SIZE (B) x1 (" ^ param.B[2] ^ ") must be greater than x0 (" ^ param.B[0] ^ ")"
    if param.B[3] <= param.B[1]
        abort "SQUIGGLY_PURGE: SIZE (B) y1 (" ^ param.B[3] ^ ") must be greater than y0 (" ^ param.B[1] ^ ")"

; --- Bounds for adaptive positioning ---
var xMin = null
var xMax = null
var yMin = null
var yMax = null

if var.explicitSize
    set var.xMin = param.B[0]
    set var.yMin = param.B[1]
    set var.xMax = param.B[2]
    set var.yMax = param.B[3]
else
    if job.build != null
        if job.build.objects != null
            var i = 0
            while var.i < #job.build.objects
                var obj = job.build.objects[var.i]
                if var.obj != null
                    if var.obj.x != null
                        var jx = 0
                        while var.jx < #var.obj.x
                            if var.obj.x[var.jx] != null
                                if var.xMin == null
                                    set var.xMin = var.obj.x[var.jx]
                                else
                                    set var.xMin = min(var.xMin, var.obj.x[var.jx])
                                if var.xMax == null
                                    set var.xMax = var.obj.x[var.jx]
                                else
                                    set var.xMax = max(var.xMax, var.obj.x[var.jx])
                            set var.jx = var.jx + 1
                    if var.obj.y != null
                        var jy = 0
                        while var.jy < #var.obj.y
                            if var.obj.y[var.jy] != null
                                if var.yMin == null
                                    set var.yMin = var.obj.y[var.jy]
                                else
                                    set var.yMin = min(var.yMin, var.obj.y[var.jy])
                                if var.yMax == null
                                    set var.yMax = var.obj.y[var.jy]
                                else
                                    set var.yMax = max(var.yMax, var.obj.y[var.jy])
                            set var.jy = var.jy + 1
                set var.i = var.i + 1

var coordinatesFound = var.xMin != null && var.xMax != null && var.yMin != null && var.yMax != null

; --- Fixed/base position and center ---
var primeX = var.startX
var primeY = var.startY
var centerX = move.axes[0].max / 2
var centerY = move.axes[1].max / 2

var offsetX = 0.0
var offsetY = 0.0
if var.direction == 0
    set var.offsetY = var.amplitude / 2
else
    set var.offsetX = var.amplitude / 2

; --- Adaptive positioning (only when bounds were found and ADAPTIVE_MODE=1) ---
if var.coordinatesFound
    if var.adaptiveMode == 1
        if (var.primeX > var.centerX && var.xMax < var.centerX) || (var.primeX < var.centerX && var.xMin > var.centerX)
            set var.primeX = {2 * var.centerX - var.primeX}
        if (var.primeY > var.centerY && var.yMax < var.centerY) || (var.primeY < var.centerY && var.yMin > var.centerY)
            set var.primeY = {2 * var.centerY - var.primeY}

        var loX = var.xMin - var.margin - var.offsetX
        var hiX = var.xMax + var.margin + var.offsetX
        if var.primeX < var.loX
            set var.primeX = var.loX
        if var.primeX > var.hiX
            set var.primeX = var.hiX

        var loY = var.yMin - var.margin - var.offsetY
        var hiY = var.yMax + var.margin + var.offsetY
        if var.primeY < var.loY
            set var.primeY = var.loY
        if var.primeY > var.hiY
            set var.primeY = var.hiY

        set var.primeX = var.primeX + var.adaptiveXOffset
        set var.primeY = var.primeY + var.adaptiveYOffset

        if var.primeX < move.axes[0].min
            set var.primeX = move.axes[0].min
        if var.primeY < move.axes[1].min
            set var.primeY = move.axes[1].min

        if var.direction == 0
            if var.primeX > move.axes[0].max
                set var.primeX = move.axes[0].max
            if var.primeY > move.axes[1].max - var.amplitude
                set var.primeY = move.axes[1].max - var.amplitude
        else
            if var.primeX > move.axes[0].max - var.amplitude
                set var.primeX = move.axes[0].max - var.amplitude
            if var.primeY > move.axes[1].max
                set var.primeY = move.axes[1].max

; --- Travel direction sign (mirrors Klipper's prime_line_way) ---
var primeWay = 1
if var.direction == 0
    if var.primeX > var.centerX
        set var.primeWay = -1
else
    if var.primeY > var.centerY
        set var.primeWay = -1

; --- Effective nozzle gap ---
var effectiveHeight = var.lineHeight
if var.solverMode
    set var.effectiveHeight = {var.lineHeight * var.squishFactor}

; Length of the final move that clears the toolhead from the line (see the escape move below)
var exitMove = 5.0

; --- LINE_WIDTH solver mode ---
if var.solverMode
    var solverWidthLimit = {0.98 * var.maxCrossSection / var.effectiveHeight}
    if var.lineWidthTarget > var.solverWidthLimit
        if var.verbose == 1
            echo "SQUIGGLY_PURGE: LINE_WIDTH exceeds what MAX_CROSS_SECTION allows at this gap;" ^ " clamping the width and extending the line to keep the purge volume."
        set var.lineWidthTarget = var.solverWidthLimit
    if (var.effectiveHeight / var.lineWidthTarget) >= 0.73
        abort "SQUIGGLY_PURGE: LINE_WIDTH is too narrow for this nozzle gap (height/width must" ^ " stay below 0.75). Increase LINE_WIDTH, decrease LINE_HEIGHT, or raise MAX_CROSS_SECTION."

    ; Estimate the arc length of a single fresh period
    var oneLen = 0.0
    var oneCurY = 0.0
    var oneStep = 1
    while var.oneStep <= var.steps
        var oneAngle = {var.oneStep / var.steps * var.TAU}
        var oneDistYRaw = {var.amplitude * (0.5 - 0.5 * cos(var.oneAngle))}
        var oneDistY = var.oneDistYRaw
        if var.oneDistY < 0.0
            set var.oneDistY = 0.0
        if var.oneDistY > var.amplitude
            set var.oneDistY = var.amplitude
        var oneRelX = var.periodLength / var.steps
        var oneRelY = var.oneDistY - var.oneCurY
        set var.oneLen = {var.oneLen + sqrt(var.oneRelX * var.oneRelX + var.oneRelY * var.oneRelY)}
        set var.oneCurY = var.oneDistY
        set var.oneStep = var.oneStep + 1

    var targetCrossSection = {var.lineWidthTarget * var.effectiveHeight}
    var requiredLength = {(var.purgeLength * var.filamentArea) / var.targetCrossSection}
    var periodsNeeded = ceil(var.requiredLength / var.oneLen)
    if var.periodsNeeded < 1
        set var.periodsNeeded = 1

    var travelSpace = 0.0
    if var.direction == 0
        if var.primeWay == 1
            set var.travelSpace = move.axes[0].max - var.primeX
        else
            set var.travelSpace = var.primeX
    else
        if var.primeWay == 1
            set var.travelSpace = move.axes[1].max - var.primeY
        else
            set var.travelSpace = var.primeY

    var periodsCap = floor((var.travelSpace - var.exitMove) / var.periodLength)
    var capReason = "available bed space"
    if exists(param.T)
        if var.periods < var.periodsCap
            set var.periodsCap = var.periods
            set var.capReason = "the PERIODS parameter"

    if var.periodsCap < 1
        abort "SQUIGGLY_PURGE: not enough room for a single period between the start position" ^ " and the edge of the bed."

    set var.periods = min(var.periodsNeeded, var.periodsCap)
    if var.periods < var.periodsNeeded
        var cappedPurge = {(var.targetCrossSection * var.periods * var.oneLen) / var.filamentArea}
        if var.verbose == 1
            echo "SQUIGGLY_PURGE: " ^ var.capReason ^ " limits the line to " ^ var.periods ^ " periods; reducing purge accordingly."
        set var.purgeLength = var.cappedPurge

    if {var.steps * var.periods} > 2000
        abort {"SQUIGGLY_PURGE: STEPS * PERIODS after the solver exceeds the maximum of 2000 (got " ^ var.steps ^ " * " ^ var.periods ^ " = " ^ (var.steps * var.periods) ^ ")"}

; --- Verify the whole path, including the escape move, stays inside the axis limits ---
var travelEnd = {var.primeWay * (var.periods * var.periodLength + var.exitMove)}
var sideEnd = max(var.amplitude, var.exitMove)
var pathXLo = var.primeX
var pathXHi = var.primeX
var pathYLo = var.primeY
var pathYHi = var.primeY
if var.direction == 0
    set var.pathXLo = min(var.primeX, var.primeX + var.travelEnd)
    set var.pathXHi = max(var.primeX, var.primeX + var.travelEnd)
    set var.pathYHi = var.primeY + var.sideEnd
else
    set var.pathYLo = min(var.primeY, var.primeY + var.travelEnd)
    set var.pathYHi = max(var.primeY, var.primeY + var.travelEnd)
    set var.pathXHi = var.primeX + var.sideEnd
if var.pathXLo < move.axes[0].min - 0.001 || var.pathXHi > move.axes[0].max + 0.001 || var.pathYLo < move.axes[1].min - 0.001 || var.pathYHi > move.axes[1].max + 0.001
    abort {"SQUIGGLY_PURGE: the purge line starting at X" ^ var.primeX ^ " Y" ^ var.primeY ^ " would cover X" ^ var.pathXLo ^ ".." ^ var.pathXHi ^ ", Y" ^ var.pathYLo ^ ".." ^ var.pathYHi ^ " (including a " ^ var.exitMove ^ " mm escape move), outside the printer limits of X" ^ move.axes[0].min ^ ".." ^ move.axes[0].max ^ ", Y" ^ move.axes[1].min ^ ".." ^ move.axes[1].max ^ ". Adjust X/Y, or reduce T, L or A."}

; --- Pass 1: total path length ---
var totalLen = 0.0
var curY = 0.0
var s = 1
while var.s <= {var.steps * var.periods}
    var angle = {var.s / var.steps * var.TAU}
    var distYRaw = {var.amplitude * (0.5 - 0.5 * cos(var.angle))}
    var distY = var.distYRaw
    if var.distY < 0.0
        set var.distY = 0.0
    if var.distY > var.amplitude
        set var.distY = var.amplitude
    var relX = var.periodLength / var.steps
    var relY = var.distY - var.curY
    set var.totalLen = {var.totalLen + sqrt(var.relX * var.relX + var.relY * var.relY)}
    set var.curY = var.distY
    set var.s = var.s + 1

; --- Sizing ---
var purgeVolume = {var.purgeLength * var.filamentArea}
var lineWidth = {var.purgeVolume / (var.effectiveHeight * var.totalLen)}

var crossSectionCorrected = false
if {var.effectiveHeight * var.lineWidth} > var.maxCrossSection
    if var.verbose == 1
        echo {"SQUIGGLY_PURGE: the requested purge length is too high and exceeds MAX_CROSS_SECTION (" ^ (var.effectiveHeight * var.lineWidth) ^ " > " ^ var.maxCrossSection ^ ")."}
    set var.purgeLength = {0.98 * (var.maxCrossSection * var.totalLen) / var.filamentArea}
    set var.purgeVolume = {var.purgeLength * var.filamentArea}
    set var.lineWidth = {var.purgeVolume / (var.effectiveHeight * var.totalLen)}
    set var.crossSectionCorrected = true
    if var.verbose == 1
        echo "SQUIGGLY_PURGE: corrected the purge length to " ^ var.purgeLength ^ " mm (line width " ^ var.lineWidth ^ " mm)"

if (var.effectiveHeight / var.lineWidth) >= 0.75
    if var.solverMode
        abort "SQUIGGLY_PURGE: the solved line is too narrow at this nozzle gap (width " ^ var.lineWidth ^ " mm at gap " ^ var.effectiveHeight ^ " mm). Increase PURGE_LENGTH, decrease LINE_HEIGHT, or shorten PERIOD_LENGTH."
    else
        if var.crossSectionCorrected
            abort "SQUIGGLY_PURGE: MAX_CROSS_SECTION limits the width to " ^ var.lineWidth ^ " mm, too narrow for a " ^ var.effectiveHeight ^ " mm gap. Decrease LINE_HEIGHT or raise MAX_CROSS_SECTION."
        else
            abort "SQUIGGLY_PURGE: the line is too tall and narrow to stick to the bed (width " ^ var.lineWidth ^ " mm at gap " ^ var.effectiveHeight ^ " mm). Decrease LINE_HEIGHT, increase PURGE_LENGTH, or shorten the path."

; --- Speed for the requested flow rate ---
var speed = {(var.flowrate / (var.effectiveHeight * var.lineWidth)) * 60}

if var.solverMode
    if var.verbose == 1
        echo "SQUIGGLY_PURGE: " ^ var.periods ^ " periods, " ^ var.totalLen ^ " mm path, " ^ var.lineWidth ^ " mm wide bead at " ^ var.effectiveHeight ^ " mm gap, purging " ^ var.purgeLength ^ " mm of filament."

; --- Setup ---
G91
M83
if move.axes[2].machinePosition < 5
    G1 Z5 F600

; --- Move to start position ---
G90
G0 X{var.primeX} Y{var.primeY} F18000

; --- Squish into the bed ---
G1 Z{var.lineHeight * var.squishFactor} F600

; --- Unretract / pressure advance priming ---
G92 E0
G1 E{var.unretractLength} F300

; --- Pass 2: emit the waveform ---
G92 E0
G91
var curY2 = 0.0
var s2 = 1
while var.s2 <= {var.steps * var.periods}
    var angle2 = {var.s2 / var.steps * var.TAU}
    var distY2Raw = {var.amplitude * (0.5 - 0.5 * cos(var.angle2))}
    var distY2 = var.distY2Raw
    if var.distY2 < 0.0
        set var.distY2 = 0.0
    if var.distY2 > var.amplitude
        set var.distY2 = var.amplitude
    var relX2 = var.periodLength / var.steps
    var relY2 = var.distY2 - var.curY2
    var eLen2 = {sqrt(var.relX2 * var.relX2 + var.relY2 * var.relY2)}
    set var.curY2 = var.distY2
    var eOut = {var.eLen2 / var.totalLen * var.purgeLength}
    if var.direction == 0
        G1 X{var.relX2 * var.primeWay} Y{var.relY2} E{var.eOut} F{var.speed}
    else
        G1 X{var.relY2} Y{var.relX2 * var.primeWay} E{var.eOut} F{var.speed}
    set var.s2 = var.s2 + 1
G90

; --- Retract and Z-hop ---
G92 E0
G1 E-0.2 F2100
G92 E0
G91
G1 Z3 F600
G90

; --- Small escape move so a slicer's own Z- move doesn't drag through the line ---
G91
if var.direction == 0
    G1 X{var.exitMove * var.primeWay} Y{var.exitMove} F18000
else
    G1 X{var.exitMove} Y{var.exitMove * var.primeWay} F18000
G90

; --- Flush the queue so this sequence completes before the caller continues ---
M400
