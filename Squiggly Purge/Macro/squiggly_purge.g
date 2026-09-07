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
; B       SIZE                 explicit bed bounds x0:y0:x1:y1       (no default)
; C       MAX_CROSS_SECTION    max extrusion cross-section, mm^2     required if W set,
;                                                                    else 5.0
;
; Caveats:
; - MAX_CROSS_SECTION (C) has no RRF-derived source or firmware-enforced
;   cap. The 5.0 mm^2 legacy default is NOT a port of Klipper's per-nozzle
;   fallback (4 * nozzle_diameter^2, e.g. 0.64 mm^2 for a 0.4mm nozzle) and
;   is considerably more permissive. Set C to match your own hotend limits.
; - Adaptive positioning (job.build.objects) is capped at 20 entries on
;   Duet 2, 40 on Duet 3, and is only populated while a job with M486
;   object labels is loaded and active. This macro is meant to run only
;   from a print's start G-code; run any other way, it silently falls
;   back to SIZE/fixed positioning.
; - Computed positions and the waveform path are NOT validated against
;   axis travel limits beyond the amplitude check below. Callers are
;   responsible for sane I/K/L/T/A combinations for their bed size.
; - This macro assumes RRF's cos() takes radians (matching how TAU is
;   used below, and matching Klipper/Python's math.cos). THIS IS
;   UNVERIFIED - CONFIRM ON REAL HARDWARE BEFORE RELYING ON THIS MACRO.
;   If cos() instead takes degrees, convert every angle with
;   `* (180 / PI)` before passing it to cos().

var TAU = 6.28318
var PI = 3.14159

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
if solverMode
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
if solverMode
    if exists(param.C)
        set var.maxCrossSection = param.C
    else
        set var.maxCrossSection = 0.0
else
    if exists(param.C)
        set var.maxCrossSection = param.C

; --- Input validation ---
if steps < 1
    abort "SQUIGGLY_PURGE: STEPS (S) must be >= 1 (got " ^ steps ^ ")"
if periods < 1
    abort "SQUIGGLY_PURGE: PERIODS (T) must be >= 1 (got " ^ periods ^ ")"
if squishFactor <= 0.0
    abort "SQUIGGLY_PURGE: SQUISH_FACTOR (Q) must be greater than 0 and at most 1 (got " ^ squishFactor ^ ")"
if squishFactor > 1.0
    abort "SQUIGGLY_PURGE: SQUISH_FACTOR (Q) must be greater than 0 and at most 1 (got " ^ squishFactor ^ ")"
if solverMode
    if lineWidthTarget <= 0.0
        abort "SQUIGGLY_PURGE: LINE_WIDTH (W) must be greater than 0 (got " ^ lineWidthTarget ^ ")"
if amplitude < 0.0
    abort "SQUIGGLY_PURGE: AMPLITUDE (A) must be >= 0 (got " ^ amplitude ^ ")"
if direction == 0
    if amplitude > move.axes[1].max - move.axes[1].min
        abort "SQUIGGLY_PURGE: AMPLITUDE (A) of " ^ amplitude ^ " exceeds the Y-axis travel span"
if direction == 1
    if amplitude > move.axes[0].max - move.axes[0].min
        abort "SQUIGGLY_PURGE: AMPLITUDE (A) of " ^ amplitude ^ " exceeds the X-axis travel span"
if direction != 0
    if direction != 1
        abort "SQUIGGLY_PURGE: LINE_DIRECTION (D) must be 0 (X) or 1 (Y), got " ^ direction
if lineHeight <= 0.0
    abort "SQUIGGLY_PURGE: LINE_HEIGHT (H) must be greater than 0 (got " ^ lineHeight ^ ")"
if periodLength <= 0.0
    abort "SQUIGGLY_PURGE: PERIOD_LENGTH (L) must be greater than 0 (got " ^ periodLength ^ ")"
if purgeLength <= 0.0
    abort "SQUIGGLY_PURGE: PURGE_LENGTH (U) must be greater than 0 (got " ^ purgeLength ^ ")"
if flowrate <= 0.0
    abort "SQUIGGLY_PURGE: FLOWRATE (F) must be greater than 0 (got " ^ flowrate ^ ")"
if solverMode
    if !exists(param.C)
        abort "SQUIGGLY_PURGE: MAX_CROSS_SECTION (C) is required when LINE_WIDTH (W) is set"
if maxCrossSection <= 0.0
    abort "SQUIGGLY_PURGE: MAX_CROSS_SECTION (C) must be greater than 0 (got " ^ maxCrossSection ^ ")"

var filamentDiameter = move.extruders[0].filamentDiameter
if filamentDiameter <= 0.0
    abort "SQUIGGLY_PURGE: extruder filament diameter must be greater than 0 (got " ^ filamentDiameter ^ ")"
var filamentArea = PI * (filamentDiameter / 2) * (filamentDiameter / 2)

if steps * periods > 2000
    abort "SQUIGGLY_PURGE: STEPS * PERIODS exceeds the maximum of 2000 (got " ^ steps ^ " * " ^ periods ^ " = " ^ (steps * periods) ^ ")"

if explicitSize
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

if explicitSize
    set var.xMin = param.B[0]
    set var.yMin = param.B[1]
    set var.xMax = param.B[2]
    set var.yMax = param.B[3]
else
    if job.build != null
        if job.build.objects != null
            var i = 0
            while i < #job.build.objects
                var obj = job.build.objects[i]
                if obj != null
                    if obj.x != null
                        var jx = 0
                        while jx < #obj.x
                            if obj.x[jx] != null
                                if xMin == null
                                    set var.xMin = obj.x[jx]
                                else
                                    set var.xMin = min(xMin, obj.x[jx])
                                if xMax == null
                                    set var.xMax = obj.x[jx]
                                else
                                    set var.xMax = max(xMax, obj.x[jx])
                            set var.jx = jx + 1
                    if obj.y != null
                        var jy = 0
                        while jy < #obj.y
                            if obj.y[jy] != null
                                if yMin == null
                                    set var.yMin = obj.y[jy]
                                else
                                    set var.yMin = min(yMin, obj.y[jy])
                                if yMax == null
                                    set var.yMax = obj.y[jy]
                                else
                                    set var.yMax = max(yMax, obj.y[jy])
                            set var.jy = jy + 1
                set var.i = i + 1

var coordinatesFound = xMin != null && xMax != null && yMin != null && yMax != null

; --- Fixed/base position and center ---
var primeX = startX
var primeY = startY
var centerX = move.axes[0].max / 2
var centerY = move.axes[1].max / 2

var offsetX = 0.0
var offsetY = 0.0
if direction == 0
    set var.offsetY = amplitude / 2
else
    set var.offsetX = amplitude / 2

; --- Adaptive positioning (only when bounds were found and ADAPTIVE_MODE=1) ---
if coordinatesFound
    if adaptiveMode == 1
        if (primeX > centerX && xMax < centerX) || (primeX < centerX && xMin > centerX)
            set var.primeX = 2 * centerX - primeX
        if (primeY > centerY && yMax < centerY) || (primeY < centerY && yMin > centerY)
            set var.primeY = 2 * centerY - primeY

        var loX = xMin - margin - offsetX
        var hiX = xMax + margin + offsetX
        if primeX < loX
            set var.primeX = loX
        if primeX > hiX
            set var.primeX = hiX

        var loY = yMin - margin - offsetY
        var hiY = yMax + margin + offsetY
        if primeY < loY
            set var.primeY = loY
        if primeY > hiY
            set var.primeY = hiY

        set var.primeX = primeX + adaptiveXOffset
        set var.primeY = primeY + adaptiveYOffset

        if primeX < move.axes[0].min
            set var.primeX = move.axes[0].min
        if primeY < move.axes[1].min
            set var.primeY = move.axes[1].min

        if direction == 0
            if primeX > move.axes[0].max
                set var.primeX = move.axes[0].max
            if primeY > move.axes[1].max - amplitude
                set var.primeY = move.axes[1].max - amplitude
        else
            if primeX > move.axes[0].max - amplitude
                set var.primeX = move.axes[0].max - amplitude
            if primeY > move.axes[1].max
                set var.primeY = move.axes[1].max

; --- Travel direction sign (mirrors Klipper's prime_line_way) ---
var primeWay = 1
if direction == 0
    if primeX > centerX
        set var.primeWay = -1
else
    if primeY > centerY
        set var.primeWay = -1

; --- Effective nozzle gap ---
var effectiveHeight = lineHeight
if solverMode
    set var.effectiveHeight = lineHeight * squishFactor

; --- LINE_WIDTH solver mode ---
if solverMode
    var solverWidthLimit = 0.98 * maxCrossSection / effectiveHeight
    if lineWidthTarget > solverWidthLimit
        if verbose == 1
            echo "SQUIGGLY_PURGE: LINE_WIDTH exceeds what MAX_CROSS_SECTION allows at this nozzle gap; clamping the width and extending the line to keep the purge volume."
        set var.lineWidthTarget = solverWidthLimit
    if (effectiveHeight / lineWidthTarget) >= 0.73
        abort "SQUIGGLY_PURGE: LINE_WIDTH is too narrow for this nozzle gap (height/width must stay below 0.75). Increase LINE_WIDTH, decrease LINE_HEIGHT, or raise MAX_CROSS_SECTION."

    ; Estimate the arc length of a single fresh period
    var oneLen = 0.0
    var oneCurY = 0.0
    var oneStep = 1
    while oneStep <= steps
        var oneAngle = oneStep / steps * TAU
        var oneDistYRaw = amplitude * (0.5 - 0.5 * cos(oneAngle))
        var oneDistY = oneDistYRaw
        if oneDistY < 0.0
            set var.oneDistY = 0.0
        if oneDistY > amplitude
            set var.oneDistY = amplitude
        var oneRelX = periodLength / steps
        var oneRelY = oneDistY - oneCurY
        set var.oneLen = oneLen + sqrt(oneRelX * oneRelX + oneRelY * oneRelY)
        set var.oneCurY = oneDistY
        set var.oneStep = oneStep + 1

    var targetCrossSection = lineWidthTarget * effectiveHeight
    var requiredLength = (purgeLength * filamentArea) / targetCrossSection
    ; ceil() is less independently confirmed than floor()/sin()/cos()/sqrt()
    ; for RRF's expression language (see design spec's function-verification
    ; caveat). If ceil() turns out not to exist on target hardware, replace
    ; this line with the floor()-only equivalent: -floor(-(requiredLength / oneLen))
    var periodsNeeded = ceil(requiredLength / oneLen)
    if periodsNeeded < 1
        set var.periodsNeeded = 1

    var travelSpace = 0.0
    if direction == 0
        if primeWay == 1
            set var.travelSpace = move.axes[0].max - primeX
        else
            set var.travelSpace = primeX
    else
        if primeWay == 1
            set var.travelSpace = move.axes[1].max - primeY
        else
            set var.travelSpace = primeY

    var periodsCap = floor(travelSpace / periodLength)
    var capReason = "available bed space"
    if exists(param.T)
        if periods < periodsCap
            set var.periodsCap = periods
            set var.capReason = "the PERIODS parameter"

    if periodsCap < 1
        abort "SQUIGGLY_PURGE: not enough room for a single period between the start position and the edge of the bed."

    set var.periods = min(periodsNeeded, periodsCap)
    if periods < periodsNeeded
        var cappedPurge = (targetCrossSection * periods * oneLen) / filamentArea
        if verbose == 1
            echo "SQUIGGLY_PURGE: " ^ capReason ^ " limits the line to " ^ periods ^ " periods; reducing purge accordingly."
        set var.purgeLength = cappedPurge

    if steps * periods > 2000
        abort "SQUIGGLY_PURGE: STEPS * PERIODS after solver adjustment exceeds the maximum of 2000 (got " ^ steps ^ " * " ^ periods ^ " = " ^ (steps * periods) ^ ")"

; --- Pass 1: total path length ---
var totalLen = 0.0
var curY = 0.0
var s = 1
while s <= steps * periods
    var angle = s / steps * TAU
    var distYRaw = amplitude * (0.5 - 0.5 * cos(angle))
    var distY = distYRaw
    if distY < 0.0
        set var.distY = 0.0
    if distY > amplitude
        set var.distY = amplitude
    var relX = periodLength / steps
    var relY = distY - curY
    set var.totalLen = totalLen + sqrt(relX * relX + relY * relY)
    set var.curY = distY
    set var.s = s + 1

; --- Sizing ---
var purgeVolume = purgeLength * filamentArea
var lineWidth = purgeVolume / (effectiveHeight * totalLen)

var crossSectionCorrected = false
if (effectiveHeight * lineWidth) > maxCrossSection
    if verbose == 1
        echo "SQUIGGLY_PURGE: the requested purge length is too high and will exceed MAX_CROSS_SECTION."
    set var.purgeLength = 0.98 * (maxCrossSection * totalLen) / filamentArea
    set var.purgeVolume = purgeLength * filamentArea
    set var.lineWidth = purgeVolume / (effectiveHeight * totalLen)
    set var.crossSectionCorrected = true
    if verbose == 1
        echo "SQUIGGLY_PURGE: corrected the purge length to " ^ purgeLength ^ " mm"

if (effectiveHeight / lineWidth) >= 0.75
    if solverMode
        abort "SQUIGGLY_PURGE: the solved line is too narrow at this nozzle gap - the purge volume is too small for even one period at this width. Increase PURGE_LENGTH, decrease LINE_HEIGHT, or use a shorter PERIOD_LENGTH."
    else
        if crossSectionCorrected
            abort "SQUIGGLY_PURGE: MAX_CROSS_SECTION limits the line width, which is too narrow for this line height. Decrease LINE_HEIGHT or raise MAX_CROSS_SECTION."
        else
            abort "SQUIGGLY_PURGE: the line is too tall and narrow to stick to the bed. Decrease LINE_HEIGHT, increase PURGE_LENGTH, or shorten the path (fewer PERIODS or a shorter PERIOD_LENGTH)."

; --- Speed for the requested flow rate ---
var speed = (flowrate / (effectiveHeight * lineWidth)) * 60

if solverMode
    if verbose == 1
        echo "SQUIGGLY_PURGE: " ^ periods ^ " periods, " ^ totalLen ^ " mm path, " ^ lineWidth ^ " mm wide bead at " ^ effectiveHeight ^ " mm gap, purging " ^ purgeLength ^ " mm of filament."

; --- Setup ---
G91
M83
if move.axes[2].machinePosition < 5
    G1 Z5 F600

; --- Move to start position ---
G90
G0 X{primeX} Y{primeY} F18000

; --- Squish into the bed ---
G1 Z{lineHeight * squishFactor} F600

; --- Unretract / pressure advance priming ---
G92 E0
G1 E{unretractLength} F300

; --- Pass 2: emit the waveform ---
G92 E0
G91
var curY2 = 0.0
var s2 = 1
while s2 <= steps * periods
    var angle2 = s2 / steps * TAU
    var distY2Raw = amplitude * (0.5 - 0.5 * cos(angle2))
    var distY2 = distY2Raw
    if distY2 < 0.0
        set var.distY2 = 0.0
    if distY2 > amplitude
        set var.distY2 = amplitude
    var relX2 = periodLength / steps
    var relY2 = distY2 - curY2
    var eLen2 = sqrt(relX2 * relX2 + relY2 * relY2)
    set var.curY2 = distY2
    var eOut = eLen2 / totalLen * purgeLength
    if direction == 0
        G1 X{relX2 * primeWay} Y{relY2} E{eOut} F{speed}
    else
        G1 X{relY2} Y{relX2 * primeWay} E{eOut} F{speed}
    set var.s2 = s2 + 1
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
if direction == 0
    G1 X{5 * primeWay} Y5 F18000
else
    G1 X5 Y{5 * primeWay} F18000
G90

; --- Flush the queue so this sequence completes before the caller continues ---
M400
