// SPDX-License-Identifier: MIT
// SPDX-FileCopyrightText: 2026 Thomas Legrand
//
// Archet probe enclosure, first iteration: three printed shells and a button plunger (README.md).
//   bottom: one piece, M3 button-head screws from below, the board resting on a ledge and six bosses;
//   host:   host-end lid, 17.3 mm over the board (light pipes, plungers, PoE vents), Ruthex inserts;
//   target: target-end lid, 9.0 mm over the board, under the shield, which sits on 2 mm spacers on its columns.
// Each lid prints top face down, with no overhang anywhere. Select with -D 'PART="host"' (bottom, host, target, plunger,
// assembly).
//
// Frame: the board frame of hardware/gen/board.py (x from the host edge, y down) drawn as [x, -y], z = 0 on the
// board's underside. All part positions come from board.scad (geom.py).

include <board.scad>

PART = "assembly";
CHK = "";      // check: one part only
$fn = 40;

// --- Board and stack ---------------------------------------------------------------------------------------
BW = BOARD[0]; BH = BOARD[1]; TOP = 1.6;   // board outline (board.scad), board top
HX = -1.04;                          // host connector faces = host wall outer face (board.py HOST_FACE)
GAP = 0.3;                           // board edge to wall
WALL = 2.0;
R_OUT = 5;                           // outer vertical edges
XJ = 62;                             // host lid end wall outer face = target lid start (board.py JOINT + 4)

// Bottom shell: floor, air under the board (THT tails reach 1.82 mm), ledge under the board edge.
FLOOR = 2.0; UNDER = 3.0; LEDGE = 1.2;
ZB = -(FLOOR + UNDER);

// Host lid (architecture.md, Enclosure heights): inner ceiling 15.3 over the board, 2 mm lid.
ZH_IN = TOP + 15.3; ZH_OUT = ZH_IN + 2.0;
// Target lid: the shield's underside is 11 mm over the board (standoff height). The lid prints top face down, so
// its columns end flush with the top; the shield sits on 2 mm M3 spacers (catalogue nylon washers or printed),
// which leave room for its through-hole tails. Lid top 9.0 mm over the board.
SHIELD_Z = TOP + 11.0; TAILS = 2.0;
ZT_OUT = SHIELD_Z - TAILS; ZT_IN = ZT_OUT - 1.8;

// Fasteners. ISO 7380 M3 button head: head 5.7 x 1.65.
SCREW = 3.4; HEAD_D = 6.2; HEAD_H = 2.0;
// Ruthex M3 x 5.7 inserts (hole 4.0, 6.7 deep) everywhere. In the target columns one insert, set from the top,
// takes the shield screw from above and the enclosure screw from below, through a clearance hole.
INS_D = 4.0; INS_LONG = 6.7;
COL_D = 7.6;
// Joint (H5, H6): sandwich board / target lid / host lid. A tongue of the target lid's top plate runs under the
// host lid to each joint screw, on a post standing on the board; the host lid's column lands on the tongue.
TONGUE_X0 = 54.0;

// Light pipes: Bivar PLP2-625, 2.92 mm press-fit hole (panel 1.2-2.4).
PIPE_HOLE = 2.92;
// Plungers over the TS-1187A buttons (top 1.5 mm over the board): 9.5 mm, the fingertip minimum for a push button
// (FAA human factors guidance, controls table: 9.5 mm), with a dished top (MIL-STD-1472: concave or high-friction
// surface). The stem narrows to PL_STEM over the switch.
PL_D = 9.5; PL_HOLE = 9.9; PL_GUIDE = 9.0; PL_GUIDE_OD = 12.7; PL_PROUD = 1.0;
PL_FLANGE = 11.5; PL_FLANGE_H = 1.0; PL_STEM = 4.5; PL_DISH = 0.5;

// Print chamfers on every edge of a part's bed face, the chamfer face 30 degrees off vertical (no elephant's foot,
// no overhang past 30 degrees): C_EDGE on the outline, C_PLUG as a lead-in around the connector wells (J7, J8, J12).
CH_ANG = 30; C_EDGE = 1.0; C_PLUG = 2.5;
function ch_h(c) = c / tan(CH_ANG);
// Well walls are WELL_T thick, thickened under the bed face to hold the lead-in (its width plus COLLAR).
WELL_T = 1.6; COLLAR = 0.8;

// Engravings: ENGRAVE deep on the side walls; on the bed face, ENGRAVE_TOP deep with a C_TEXT chamfer at 30 degrees
// around every glyph (the first layer's elephant's foot would close the letters otherwise), in ENG_STEPS steps.
C_TEXT = 0.5; ENGRAVE_TOP = 0.9; ENG_STEPS = 4;
ENGRAVE = 0.6; FONT = "Arial Black:style=Regular"; FONT_NARROW = "Arial:style=Bold";

// --- Helpers -----------------------------------------------------------------------------------------------
function part(ref) = PARTS[search([ref], PARTS)[0]];
function hole(ref) = HOLES[search([ref], HOLES)[0]];
function cx(p) = (p[1] + p[3]) / 2;
function cy(p) = (p[2] + p[4]) / 2;
function ox(p) = p[7];                     // footprint origin: actuator, light pipe and buzzer axes
function oy(p) = p[8];

// Box in board coordinates: x0..x1, y0..y1 (y down), z0..z1.
module bbox(x0, y0, x1, y1, z0, z1) { translate([x0, -y1, z0]) cube([x1 - x0, y1 - y0, z1 - z0]); }
// Rounded box, all four vertical edges at radius r.
module rbox(x0, y0, x1, y1, z0, z1, r) {
    hull() for (x = [x0 + r, x1 - r], y = [y0 + r, y1 - r]) translate([x, -y, z0]) cylinder(r = r, h = z1 - z0);
}
// Rounded on one end only (x0 if end < 0, x1 otherwise): the lid ends that meet at the joint stay square.
module rbox_end(x0, y0, x1, y1, z0, z1, r, end) {
    hull() {
        if (end < 0) bbox(x1 - r, y0, x1, y1, z0, z1); else bbox(x0, y0, x0 + r, y1, z0, z1);
        for (y = [y0 + r, y1 - r]) translate([end < 0 ? x0 + r : x1 - r, -y, z0]) cylinder(r = r, h = z1 - z0);
    }
}
module rbox_any(x0, y0, x1, y1, z0, z1, r, end) {
    if (end == 0) rbox(x0, y0, x1, y1, z0, z1, r); else rbox_end(x0, y0, x1, y1, z0, z1, r, end);
}
// Outer body with its bed-face edges chamfered: the face at z1 (lids, top face down) or z0 (bottom). end as
// rbox_end, 0 for all corners rounded; cx0 = false leaves the x0 edge sharp (the target lid's edge against the host
// lid's end wall).
module chamfered(x0, y0, x1, y1, z0, z1, r, end, c, at_top = true, cx0 = true) {
    h = ch_h(c);
    zb = at_top ? z1 - 0.01 : z0;
    hull() {
        rbox_any(x0, y0, x1, y1, at_top ? z0 : z0 + h, at_top ? z1 - h : z1, r, end);
        rbox_any(x0 + (cx0 ? c : 0), y0 + c, x1 - c, y1 - c, zb, zb + 0.01, r - c, end);
    }
}
// Lead-in around a well opening on the bed face at z1: c = [x0 side, y0 side, x1 side, y1 side].
module funnel(x0, y0, x1, y1, z1, c) {
    g = tan(CH_ANG);
    hull() {
        bbox(x0, y0, x1, y1, z1 - ch_h(max(c)) - 0.01, z1 - ch_h(max(c)));
        bbox(x0 - c[0] - g, y0 - c[1] - g, x1 + c[2] + g, y1 + c[3] + g, z1 + 0.99, z1 + 1);
    }
}
// Thickening around a well (inner box x0..x1, y0..y1) under the bed face z1, to hold its lead-in: the lead-in
// plus COLLAR at the bed face, tapering to the well wall below (no overhang, little room taken in the cavity).
module collar(x0, y0, x1, y1, z1, c) {
    zc = z1 - ch_h(max(c)) - 0.6;
    hull() {
        bbox(x0 - WELL_T, y0 - WELL_T, x1 + WELL_T, y1 + WELL_T, zc, zc + 0.01);
        bbox(x0 - c[0] - COLLAR, y0 - c[1] - COLLAR, x1 + c[2] + COLLAR, y1 + c[3] + COLLAR, z1 - 0.01, z1);
    }
}
module at(ref) { h = hole(ref); translate([h[1], -h[2], 0]) children(); }
module label(t, size = 3.5, font = FONT, spacing = 1) {
    text(t, size = size, font = font, halign = "center", valign = "center", spacing = spacing);
}
// Engraving on the bed face at z, reading along +x turned by rot: stacked slices, each offset to the chamfer line
// at its top (layer-sized steps, none past 30 degrees).
module engrave_top(x, y, z, t, size = 3.5, font = FONT, rot = 0, spacing = 1.12) {
    h = ch_h(C_TEXT); n = ENG_STEPS;
    translate([x, -y, z]) rotate(rot) {
        translate([0, 0, -ENGRAVE_TOP]) linear_extrude(ENGRAVE_TOP - h + 0.01) label(t, size, font, spacing);
        for (i = [0 : n - 1]) translate([0, 0, -h * (n - i) / n])
            linear_extrude(h / n + (i == n - 1 ? 1 : 0.01)) offset(r = C_TEXT * (i + 1) / n) label(t, size, font, spacing);
    }
}
// Engraving on the host face (x = HX), read from outside.
module engrave_host(y, z, t, size) { translate([HX + ENGRAVE, -y, z]) rotate([90, 0, -90]) linear_extrude(2) label(t, size); }
// Engraving on the target face, read from outside.
module engrave_target(x, y, z, t, size) { translate([x - ENGRAVE, -y, z]) rotate([90, 0, 90]) linear_extrude(2) label(t, size); }

// Outer extents.
X_OUT = BW + GAP + WALL; Y0_OUT = -GAP - WALL; Y1_OUT = BH + GAP + WALL;
CAV_X0 = HX + WALL;

// --- Wall openings (cut from every shell) ------------------------------------------------------------------
M = 0.3;   // clearance around a connector face
module host_openings() {
    for (r = ["J1", "J3"]) { p = part(r); bbox(HX - 1, p[2] - M, CAV_X0 + 0.5, p[4] + M, TOP, p[6] + M); }
    // USB-C: the shell sits 1 mm into the board edge
    for (r = ["J2", "J5"]) usbc(part(r), M, HX - 1, CAV_X0 - HX + 1.5);
}
// USB-C shell (stadium section) grown by m, from x0 over len along x.
module usbc(p, m, x0, len) {
    translate([x0, -cy(p), (p[5] + p[6]) / 2]) rotate([0, 90, 0])
        hull() for (d = [-1, 1]) translate([0, d * ((p[4] - p[2]) / 2 - (p[6] - p[5]) / 2), 0])
            cylinder(d = p[6] - p[5] + 2 * m, h = len);
}
J9P = part("J9"); SW4P = part("SW4"); J7P = part("J7"); J8P = part("J8");
// J7 well, sized on the STDC14 cable's socket (Samtec FFSD-07-D print: 7 x 1.27 + 4.19 = 13.08 long, 5.08 wide),
// open through the end wall: the ribbon leaves the socket across its long axis, toward the target edge.
FFSD = [5.08, 7 * 1.27 + 4.19];
W7 = [cx(J7P) - FFSD[0] / 2 - M, cy(J7P) - FFSD[1] / 2 - M, cy(J7P) + FFSD[1] / 2 + M];   // x0, y0, y1
C7 = [C_PLUG, 2.0, 0, C_PLUG];   // 2.0 toward J9, whose top stands just under the lid
SW4_Y = cy(SW4P); SW4_SLOT = 5.5;
// Pmod ports (J13 top wall, J14 target wall): the module plugs in flat, outward, through the wall. Digilent Pmod
// Interface Specification 1.2.0 p. 3: single-connector modules "should be 0.8" wide" (wider ones exist); it gives
// no thickness. Height: the CJT A2541HWR-2x6P socket's lower contact row stands PMOD_ROW over the board (catalogue
// p. A-387); a right-angle male header puts its lower row 1.27 over the module's board, whose 1.6 mm board then
// spans PMOD_ROW - 1.27 - 1.6 to PMOD_ROW - 1.27 over the probe's board top, and its header body 5.08 above that.
PMOD_W = 0.8 * 25.4; PMOD_ROW = 1.60;
PMOD_Z0 = TOP + PMOD_ROW - 1.27 - 1.6 - M; PMOD_Z1 = TOP + PMOD_ROW - 1.27 + 5.08 + M;
module pmod_opening(ref) {
    p = part(ref);
    if (p[1] > BW - 20) {        // target wall
        c = cy(p); bbox(BW - 1, c - PMOD_W / 2 - M, X_OUT + 1, c + PMOD_W / 2 + M, PMOD_Z0, PMOD_Z1);
    } else {                     // top wall
        c = cx(p); bbox(c - PMOD_W / 2 - M, Y0_OUT - 1, c + PMOD_W / 2 + M, 1, PMOD_Z0, PMOD_Z1);
    }
}
// Handler terminal J15 (bottom wall): Kefa KF2EDGK-3.5-8P plug (drawing KF2EDGK-3.5 rev. A, 2021-03-15): length
// P x 3.5 + 0.8 (28.8 for 8 poles), 11.10 high, 15.70 deep of which a 6.65 tongue enters the header; screws on top,
// wires from the back. Mated, its 11.10 body starts at the header face (the board edge) and stands above the target
// lid (9.0): the lid opens from the board up through the outer wall and the top over the plug, as J12's well.
J15P = part("J15");
KF_PLUG = [8 * 3.5 + 0.8, 11.10, 15.70, 6.65];   // length, height, depth, tongue
J15_NOTCH = [cx(J15P) - KF_PLUG[0] / 2 - M, cx(J15P) + KF_PLUG[0] / 2 + M, BH - M];   // x0, x1, inner y
module target_openings() {
    for (r = ["J13", "J14"]) pmod_opening(r);
    bbox(J15_NOTCH[0], J15_NOTCH[2], J15_NOTCH[1], Y1_OUT + 1, TOP, 50);
    // J9: plug enters through the end wall
    bbox(J9P[1] - 1, J9P[2] - M, X_OUT + 1, J9P[4] + M, TOP, J9P[6] + M);
    // J7 well, open from the board up and through the end wall: the ribbon leaves flat under the shield
    bbox(W7[0], W7[1], X_OUT + 1, W7[2], TOP, 50);
    // SW4: knob slot and a finger recess in the outer face
    bbox(BW, SW4_Y - SW4_SLOT / 2, X_OUT + 1, SW4_Y + SW4_SLOT / 2, SW4P[5] - 0.3, SW4P[6] + 0.4);
    bbox(X_OUT - 1.3, SW4_Y - 4.5, X_OUT + 1, SW4_Y + 4.5, SW4P[5] - 1.0, SW4P[6] + 1.2);
}

// --- Bottom shell ------------------------------------------------------------------------------------------
module bottom() {
    difference() {
        union() {
            difference() {
                chamfered(HX, Y0_OUT, X_OUT, Y1_OUT, ZB, TOP, R_OUT, 0, C_EDGE, at_top = false);
                rbox(-GAP, -GAP, BW + GAP, BH + GAP, 0, TOP + 1, 4 + GAP);                     // board pocket
                rbox(LEDGE, LEDGE, BW - LEDGE, BH - LEDGE, ZB + FLOOR, 1, 4 - LEDGE + 0.5);    // air under the board
            }
            for (h = HOLES) translate([h[1], -h[2], ZB]) cylinder(d = 8, h = -ZB);
        }
        for (h = HOLES) translate([h[1], -h[2], ZB - 1]) {
            cylinder(d = SCREW, h = 10);
            cylinder(d = HEAD_D, h = HEAD_H + 1);
        }
        host_openings();
        target_openings();
        // Labels under the connectors, read from the cable side: between the floor chamfer and the board pocket.
        zl = (ZB + ch_h(C_EDGE)) / 2; sl = 2.6;
        engrave_host(cy(part("J3")), zl, "PoE", sl);
        engrave_host(cy(part("J1")), zl, "VIN", sl);
        engrave_host(cy(part("J2")), zl, "PD", sl);
        engrave_host(cy(part("J5")), zl, "HS", sl);
        engrave_target(X_OUT, SW4_Y, zl, "TERM", sl);
        engrave_target(X_OUT, cy(J9P), zl, "BUS", sl);
        engrave_target(X_OUT, cy(J7P), zl, "SWD", sl);
    }
}

// --- Host lid ----------------------------------------------------------------------------------------------
J12P = part("J12");
// J12 well, open from the board up, through the long wall and on the joint side (the strip of end wall left
// beside it would break off).
NOTCH = [J12P[1] - 1.0, XJ + 1, J12P[2] - 1.4];   // x0, x1, inner y
// J8 well (ESP-Prog header, top long edge): open from the board up and through the outer wall, so the socket
// goes straight down and the ribbon leaves sideways. Sized on a 2 x 3 IDC socket: 12.3 long (Multicomp
// MC-254-06), 6.4 wide, plus 1 mm for a polarisation bump on the inner side.
IDC6 = [12.3, 6.4 + 1.0];
W8 = [cx(J8P) - IDC6[0] / 2 - M, cx(J8P) + IDC6[0] / 2 + M, cy(J8P) + 3.2 + 1.0 + M];   // x0, x1, inner y
C8 = [C_PLUG, 0, C_PLUG, C_PLUG];
C12 = [C_PLUG, C_PLUG, 0, 0];
LEDS = [["D11", "PASS", -1], ["D12", "FAIL", -1], ["D10", "STAT", -1],
        ["D13", "LINK", 1], ["D14", "", 1], ["D19", "BUS", 1]];   // label above (-1) or below (+1) the LED
BUTTONS = [["SW2", "GO", -1], ["SW3", "STOP", 1]];              // label left (-1) or right (+1)

TONGUES = [["H5", 0, hole("H5")[2] + 4.5], ["H6", hole("H6")[2] - 4.5, J12P[2] - 0.5]];   // ref, y0, y1
module tongue(t) bbox(TONGUE_X0, t[1], XJ + 1, t[2], ZT_IN, ZT_OUT);
module post(t) intersection() {
    at(t[0]) translate([0, 0, TOP]) cylinder(d = COL_D, h = ZT_IN - TOP + 0.01);
    bbox(0, t[1], BW, t[2], 0, ZT_OUT);
}
J12W = TONGUE_X0 - 0.2;   // the J12 well's inner wall reaches the board up to here; past it, the H6 post closes

module host_outer() chamfered(HX, Y0_OUT, XJ, Y1_OUT, TOP, ZH_OUT, R_OUT, -1, C_EDGE);
module host() {
    difference() {
        intersection() { host_outer(); union() {
            difference() {
                host_outer();
                bbox(CAV_X0, -GAP, XJ - WALL, BH + GAP, TOP - 1, ZH_IN);
                // the end wall stops at the target lid's ceiling: no keep-out band across the board under it
                bbox(XJ - WALL - 1, -GAP, XJ + 1, BH + GAP, TOP - 1, ZT_IN);
            }
            // J12 well walls, down to the board (no shelf: it would print over air); past J12W, down to the
            // tongue, the H6 post closes below
            bbox(NOTCH[0] - 1.6, NOTCH[2] - 1.6, J12W, NOTCH[2], TOP, ZH_OUT);
            bbox(J12W, NOTCH[2] - 1.6, XJ, NOTCH[2], ZT_OUT, ZH_OUT);
            bbox(NOTCH[0] - 1.6, NOTCH[2] - 1.6, NOTCH[0], Y1_OUT, TOP, ZH_OUT);
            // collar under the J12 lead-in; J8 well walls and collar (the wall toward the joint stays 1 mm, clear
            // of the H5 tongue)
            collar(NOTCH[0], NOTCH[2], XJ, Y1_OUT, ZH_OUT, C12);
            bbox(W8[0] - 1.0, Y0_OUT, W8[1] + 1.0, W8[2] + WELL_T, TOP, ZH_OUT);
            collar(W8[0], Y0_OUT, W8[1], W8[2], ZH_OUT, C8);
            // insert columns; at H5 and H6 they land on the target lid's tongues
            for (r = ["H1", "H4"]) at(r) translate([0, 0, TOP]) cylinder(d = COL_D, h = ZH_IN - TOP);
            for (r = ["H5", "H6"]) at(r) translate([0, 0, ZT_OUT]) cylinder(d = COL_D, h = ZH_IN - ZT_OUT);
            // plunger guides
            for (b = BUTTONS) { p = part(b[0]); translate([ox(p), -oy(p), ZH_IN - PL_GUIDE])
                cylinder(d = PL_GUIDE_OD, h = PL_GUIDE); }
        } }
        // J12 and J8 wells, open from the board through the outer wall (a wall strip left under an opening
        // would print as a bridge), with their lead-ins
        bbox(NOTCH[0], NOTCH[2], NOTCH[1], Y1_OUT + 1, TOP - 1, ZH_OUT + 1);
        bbox(W8[0], Y0_OUT - 1, W8[1], W8[2], TOP - 1, ZH_OUT + 1);
        funnel(NOTCH[0], NOTCH[2], NOTCH[1], Y1_OUT + 1, ZH_OUT, C12);
        funnel(W8[0], Y0_OUT - 1, W8[1], W8[2], ZH_OUT, C8);
        for (r = ["H1", "H4"]) at(r) translate([0, 0, TOP - 1]) cylinder(d = INS_D, h = INS_LONG + 1);
        for (r = ["H5", "H6"]) at(r) translate([0, 0, ZT_OUT - 1]) cylinder(d = INS_D, h = INS_LONG + 1);
        // the tongues pass under the end wall, which rests on them
        for (t = TONGUES) bbox(XJ - WALL - 1, t[1] - 0.2, XJ + 1, t[2] + 0.2, TOP - 1, ZT_OUT);
        host_openings();
        // vents over the DP5700: lid slots, and intake slots low in the top long wall
        u = part("U6");
        for (x = [u[1] + 2 : 4 : u[3] - 1]) {
            hull() for (y = [u[2] + 3, u[4] - 3]) translate([x, -y, ZH_IN - 1]) cylinder(d = 2, h = 5);
            if (x < W8[0] - 3)
                hull() for (z = [TOP + 3, TOP + 9]) translate([x, -Y0_OUT + 1, z]) rotate([90, 0, 0]) cylinder(d = 2, h = 4);
        }
        // light pipes, plungers, buzzer
        for (l = LEDS) { p = part(l[0]); translate([ox(p), -oy(p), ZH_IN - 1]) cylinder(d = PIPE_HOLE, h = 5); }
        for (b = BUTTONS) { p = part(b[0]); translate([ox(p), -oy(p), ZH_IN - PL_GUIDE - 1])
            cylinder(d = PL_HOLE, h = PL_GUIDE + 5); }
        bz = part("BZ1");
        for (a = [0 : 60 : 300]) translate([ox(bz) + 2.6 * cos(a), -oy(bz) + 2.6 * sin(a), ZH_IN - 1]) cylinder(d = 1.5, h = 5);
        translate([ox(bz), -oy(bz), ZH_IN - 1]) cylinder(d = 1.5, h = 5);
        // markings
        for (l = LEDS) { p = part(l[0]); engrave_top(ox(p), oy(p) + l[2] * 4.0, ZH_OUT, l[1], 2.4, FONT_NARROW, spacing = 1.05); }
        for (b = BUTTONS) { p = part(b[0]); engrave_top(ox(p) + b[2] * (PL_HOLE / 2 + (b[2] > 0 ? 6.0 : 4.0)), oy(p), ZH_OUT, b[1], 2.6, FONT_NARROW, spacing = 1.05); }
        // name across the width, at the joint end, read from the target end
        engrave_top(56, BH / 2 - 4, ZH_OUT, "ARCHET", 6, rot = 90);
        engrave_top((W8[0] + W8[1]) / 2, W8[2] + C_PLUG + 3.5, ZH_OUT, "ESP", 3.2);
    }
}

// --- Target lid --------------------------------------------------------------------------------------------
module target() {
    difference() {
        union() {
            difference() {
                chamfered(XJ, Y0_OUT, X_OUT, Y1_OUT, TOP, ZT_OUT, R_OUT, 1, C_EDGE, cx0 = false);
                bbox(XJ - 1, -GAP, BW + GAP, BH + GAP, TOP - 1, ZT_IN);
            }
            // J7 well walls, down to the board, and the collar under its lead-in
            bbox(W7[0] - WELL_T, W7[1] - WELL_T, BW + GAP, W7[2] + WELL_T, TOP, ZT_OUT);
            collar(W7[0], W7[1], BW + GAP - COLLAR, W7[2], ZT_OUT, C7);
            // corner columns, flush with the top: enclosure screw from below, shield screw from above
            for (r = ["H2", "H3"]) at(r) translate([0, 0, TOP]) cylinder(d = COL_D, h = ZT_OUT - TOP);
            for (t = TONGUES) { tongue(t); post(t); }
        }
        for (r = ["H2", "H3"]) at(r) {
            translate([0, 0, TOP - 1]) cylinder(d = SCREW, h = ZT_OUT - TOP + 2);
            translate([0, 0, ZT_OUT - INS_LONG]) cylinder(d = INS_D, h = INS_LONG + 1);
        }
        for (r = ["H5", "H6"]) at(r) translate([0, 0, TOP - 1]) cylinder(d = SCREW, h = ZT_OUT - TOP + 2);
        // shield headers through the lid
        for (r = ["J10", "J11"]) { p = part(r); bbox(p[1] - 0.4, p[2] - 0.4, p[3] + 0.4, p[4] + 0.4, TOP, 50); }
        // J9 top stands 0.1 over the lid's underside: local relief
        bbox(J9P[1] - 0.4, J9P[2] - 0.4, BW + GAP, J9P[4] + 0.4, ZT_IN - 1, J9P[6] + 0.5);
        target_openings();
        funnel(W7[0], W7[1], X_OUT + 1, W7[2], ZT_OUT, C7);
        // markings, clear of the J9 relief (thin lid over it) and of the J7 lead-in
        xl = J9P[1] - 9;
        engrave_top(xl, SW4_Y, ZT_OUT, "TERM", 3.2);
        engrave_top(xl, cy(J9P), ZT_OUT, "BUS", 3.2);
        engrave_top(xl, cy(J7P), ZT_OUT, "SWD", 3.2);
        engrave_top(cx(part("J10")), part("J10")[4] + 4, ZT_OUT, "SHIELD IO", 3.2);
        engrave_top(cx(part("J11")), part("J11")[2] - 4, ZT_OUT, "SHIELD SVC", 3.2);
    }
}

// --- Plunger (prints standing, flange chamfered underneath) ------------------------------------------------
SW_TOP = part("SW2")[6];
PL_LEN = ZH_OUT + PL_PROUD - SW_TOP - 0.1;
PL_FLANGE_Z = ZH_IN - PL_GUIDE - 0.3 - SW_TOP;   // flange top, from the plunger's bottom end
module plunger() {
    zf = PL_FLANGE_Z - PL_FLANGE_H;                       // flange underside
    rd = PL_D / 2 - 0.8; rs = (rd * rd + PL_DISH * PL_DISH) / (2 * PL_DISH);   // dish sphere
    difference() {
        union() {
            translate([0, 0, PL_FLANGE_Z]) cylinder(d = PL_D, h = PL_LEN - PL_FLANGE_Z - 0.4);
            translate([0, 0, PL_LEN - 0.4]) cylinder(d1 = PL_D, d2 = PL_D - 0.8, h = 0.4);
            translate([0, 0, zf]) cylinder(d = PL_FLANGE, h = PL_FLANGE_H);
            // 45-degree cone from the stem out to the flange, the stem's foot on the switch
            cylinder(d1 = PL_STEM, d2 = PL_FLANGE, h = zf);
        }
        translate([0, 0, PL_LEN - PL_DISH + rs]) sphere(r = rs, $fn = 96);
    }
}

// --- Selection ---------------------------------------------------------------------------------------------
module board_model() { color("darkgreen") import("board.stl"); color("silver") import("parts.stl"); }

if (PART == "bottom") bottom();
else if (PART == "host") host();
else if (PART == "target") target();
else if (PART == "plunger") plunger();
else if (PART == "plungers") for (b = BUTTONS) { p = part(b[0]); translate([ox(p), -oy(p), SW_TOP + 0.1]) plunger(); }
else if (PART == "assembly") {
    board_model();
    color("dimgray") bottom();
    color("steelblue", 0.85) host();
    color("darkorange", 0.85) target();
    for (b = BUTTONS) { p = part(b[0]); color("white") translate([ox(p), -oy(p), SW_TOP + 0.1]) plunger(); }
}
else if (PART == "check") {
    // Interference between each shell and the part bodies (boxes from the 3D models, body part only).
    for (p = PARTS) if (p[0] != "SW4" && (CHK == "" || p[0] == CHK)) intersection() {
        if (p[0] == "J2" || p[0] == "J5") usbc(p, 0, p[1], p[3] - p[1]);
        else bbox(p[1], p[2], p[3], p[4], max(p[5], TOP), p[6]);
        union() { bottom(); host(); target(); }
    }
}
