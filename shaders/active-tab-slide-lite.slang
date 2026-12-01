#language slang 2026

import kitty_custom_shader_types;

// Horizontal corner radius in pixels at the reference 53 px tab height.
static const float CORNER_RADIUS = 24.8;
// Center the outline on the first and last tab pixels for vertical antialiasing.
static const float HIGHLIGHT_Y_INSET_PX = 0.5;
// tab_bar.py writes a record of RECORD_CELLS cells ending in the last column
// of the bar; see RECORD_SIGNATURE there. Geometry comes from that record, so
// font size, display scale and margins are not hardcoded here.
static const int RECORD_CELLS = 8;
// How far in from the right window edge to look for the record, and the
// largest cell width accepted, both in pixels.
static const int MAX_SCAN_PX = 256;
static const int MAX_CELL_WIDTH_PX = 256;

// Match these sRGB values (0–255) to sliding-tabs.conf.
static const float3 ACTIVE_BACKGROUND = float3(203, 166, 247);
static const float3 ACTIVE_TITLE = float3(30, 30, 46);
static const float3 ACTIVE_INDEX = float3(88, 91, 112);
static const float3 INACTIVE_TITLE = float3(205, 214, 244);
static const float3 INACTIVE_INDEX = float3(147, 153, 178);
// Per-tab colors: keep in sync with TAB_COLORS in tab_bar.py, same order.
// The record refers to them by position counted from 1; 0 means the theme
// colors above. A colored tab has its title in the color while inactive and
// the color as its highlight while active.
static const int TAB_COLOR_COUNT = 8;
static const float3 TAB_COLORS[TAB_COLOR_COUNT] = {
    float3(243, 139, 168),  // Red
    float3(250, 179, 135),  // Orange
    float3(249, 226, 175),  // Yellow
    float3(166, 227, 161),  // Green
    float3(137, 220, 235),  // Cyan
    float3(137, 180, 250),  // Blue
    float3(180, 190, 254),  // Purple
    float3(245, 194, 231),  // Pink
};

float linear_channel(float srgb) {
    float value = srgb / 255.0;
    return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4);
}

float3 linear_rgb(float3 srgb) {
    return float3(linear_channel(srgb.r), linear_channel(srgb.g), linear_channel(srgb.b));
}

int read_marker(KittyTexture texture, float2 pixel, float x, float y, int signature) {
    float3 sample_color = texture.Sample(float2(x * pixel.x, y)).rgb;
    if (any(sample_color < 0.10)) return -1;
    float3 srgb = 1.055 * pow(sample_color, float3(1.0 / 2.4)) - 0.055;
    int3 levels = int3(round((srgb * 255.0 - 96.0) / 5.0));
    if (any(levels < 0) || any(levels > 31)) return -1;
    int value = (levels.x << 10) | (levels.y << 5) | levels.z;
    return (value >> 13) == signature ? value & 8191 : -1;
}

float coverage_of(float3 color, float3 background, float3 ink) {
    float3 delta = ink - background;
    return saturate(dot(color - background, delta) / max(dot(delta, delta), 0.00001));
}

// Highlight color and inactive title color of a tab color index, linear RGB.
float3 tab_highlight(int index) {
    return linear_rgb(index == 0 ? ACTIVE_BACKGROUND : TAB_COLORS[max(index - 1, 0)]);
}

float3 tab_title(int index) {
    return linear_rgb(index == 0 ? INACTIVE_TITLE : TAB_COLORS[max(index - 1, 0)]);
}

// The ink that explains a text pixel best, with its coverage.
struct Ink {
    float3 color;
    float coverage;
    float error;
    bool number;
};

Ink fit_ink(float3 color, float3 background, float3 ink, bool number, Ink best) {
    float coverage = coverage_of(color, background, ink);
    float error = distance(color, lerp(background, ink, coverage));
    if (error >= best.error) return best;
    return { ink, coverage, error, number };
}

struct CornerSamples {
    float4 insets;
    float4 coverage;
};

// Fit the measured inset macOS corner profile, normalized to the tab height.
CornerSamples sample_corners(float row_y, float row_height) {
    float y_inset = min(HIGHLIGHT_Y_INSET_PX, (row_height - 1.0) * 0.5);
    float radius = clamp(CORNER_RADIUS * (row_height / 53.0), 0.0, row_height * 0.75);
    float vertical_radius = max(0.001, min(radius * (23.1 / 24.8), row_height * 0.5 - y_inset));
    // Integrate coverage over the pixel's height as well as its width.
    float4 y = row_y + float4(-0.375, -0.125, 0.125, 0.375);
    float4 distance_from_edge = min(y, row_height - y) - y_inset;
    float4 u = 1.0 - sqrt(saturate(distance_from_edge / vertical_radius));
    return { radius * pow(u, float4(2.14)), step(float4(0.0), distance_from_edge) };
}

// Composite a layer with straight-alpha color `top` and coverage `top_a` over
// a straight-alpha layer. Returns straight alpha, as the pipeline expects.
float4 over(float3 top, float top_a, float3 bottom, float bottom_a) {
    float a = top_a + bottom_a * (1.0 - top_a);
    float3 premultiplied = top * top_a + bottom * bottom_a * (1.0 - top_a);
    return float4(premultiplied / max(a, 0.00001), a);
}

// background_alpha is the alpha of the translucent default background
// (background_opacity); the active tab fill is opaque. highlight is the color
// of the moving fill, target_color the color index of the active tab.
float4 paint_slide(float4 color, float x, CornerSamples corners, float3 background,
                   float background_alpha, float3 highlight, int target_color,
                   float2 visible, float2 target) {
    bool under_target = x >= target.x && x < target.y;
    float distance_to_side = min(x - visible.x, visible.y - x);
    if (!under_target && distance_to_side < 0.0) return color;

    float4 coverage = corners.coverage * saturate(distance_to_side - corners.insets + 0.5);
    float fill = dot(coverage, float4(0.25));
    float4 new_background = over(highlight, fill, background, background_alpha);

    // Recover text coverage from the colors kitty drew the labels in and
    // composite it in place over the moving fill. The labels never translate.
    // kitty drew the active tab over its own highlight; elsewhere the title
    // can be in any tab color, so the best fitting one is taken.
    float3 inactive_number = linear_rgb(INACTIVE_INDEX);
    float3 active_title = linear_rgb(ACTIVE_TITLE);
    float3 active_number = linear_rgb(ACTIVE_INDEX);
    float3 original_background = under_target ? tab_highlight(target_color) : background;
    Ink none = { float3(0.0), 0.0, 1e9, false };
    Ink ink;
    float3 inactive_title;
    if (under_target) {
        ink = fit_ink(color.rgb, original_background, active_number, true, none);
        ink = fit_ink(color.rgb, original_background, active_title, false, ink);
        inactive_title = tab_title(target_color);
    } else {
        ink = fit_ink(color.rgb, original_background, inactive_number, true, none);
        for (int i = 0; i <= TAB_COLOR_COUNT; ++i)
            ink = fit_ink(color.rgb, original_background, tab_title(i), false, ink);
        inactive_title = ink.color;
    }
    float3 text = ink.number ? lerp(inactive_number, active_number, fill)
                             : lerp(inactive_title, active_title, fill);
    // kitty composites text premultiplied over the translucent background, so
    // the straight-alpha blend weight is coverage / alpha: scale it back.
    return over(text, ink.coverage * color.a, new_background.rgb, new_background.a);
}


struct BarRecord {
    bool valid;
    int color;         // color index of the active tab, see TAB_COLORS
    int source_color;  // color index the highlight fades from
    float progress;    // how far the fade has gone, 0 to 1
    float2 visible;    // current highlight left/right edge, px
    float2 target;     // active tab left/right edge, px
    float grid_left;   // left edge of the tab bar cell grid, px
    float row_height;  // tab bar row height, px
    float start;       // left edge of the record cells, px
    float right_end;   // right edge of the cell grid, px
};

BarRecord no_record() {
    BarRecord r;
    r.valid = false;
    r.color = 0;
    r.source_color = 0;
    r.progress = 1.0;
    r.visible = float2(0.0);
    r.target = float2(0.0);
    r.grid_left = 0.0;
    r.row_height = 0.0;
    r.start = 0.0;
    r.right_end = 0.0;
    return r;
}

// Find and validate the record. edge_y is the centre of the bar's pixel row
// next to the central area; dir is +1 when the bar grows upwards (bar at the
// top of the window) and -1 when it grows downwards (bar at the bottom).
BarRecord find_record(KittyTexture tex, float2 pixel, float viewport_width, float edge_y, float dir) {
    // The last record cell holds the cell width. Only blank margin and spare
    // pixels lie between it and the right window edge.
    int cell_width = -1;
    float right_end = 0.0;
    for (int i = 0; i < MAX_SCAN_PX; ++i) {
        float x = viewport_width - 0.5 - float(i);
        if (x < 0.0) break;
        int value = read_marker(tex, pixel, x, edge_y, 3);
        if (value >= 0) {
            cell_width = value;
            right_end = x + 0.5;
            break;
        }
    }
    if (cell_width < 2 || cell_width > MAX_CELL_WIDTH_PX) return no_record();
    float cw = float(cell_width);
    float start = right_end - float(RECORD_CELLS) * cw;
    if (start < 0.0) return no_record();
    // Reject look-alike pixels: the cell must span exactly one cell width
    // and exactly the published row height.
    if (read_marker(tex, pixel, right_end - cw + 0.5, edge_y, 3) != cell_width) return no_record();
    int row_height = read_marker(tex, pixel, right_end - 1.5 * cw, edge_y, 1);
    if (row_height < 2) return no_record();
    float probe_x = right_end - 0.5 * cw;
    float far_y = edge_y + dir * (float(row_height) - 1.0) * pixel.y;
    if (read_marker(tex, pixel, probe_x, far_y, 3) != cell_width) return no_record();
    float beyond_y = edge_y + dir * float(row_height) * pixel.y;
    if (beyond_y > 0.0 && beyond_y < 1.0 && read_marker(tex, pixel, probe_x, beyond_y, 3) == cell_width)
        return no_record();

    float center = start + 0.5 * cw;
    int colors = read_marker(tex, pixel, center, edge_y, 2);
    int left = read_marker(tex, pixel, center + cw, edge_y, 1);
    int right = read_marker(tex, pixel, center + 2.0 * cw, edge_y, 2);
    int target_left = read_marker(tex, pixel, center + 3.0 * cw, edge_y, 3);
    int target_right = read_marker(tex, pixel, center + 4.0 * cw, edge_y, 2);
    int grid_left = read_marker(tex, pixel, center + 5.0 * cw, edge_y, 2);
    int color = colors & 15;
    int source_color = (colors >> 4) & 15;
    if (colors < 0 || color > TAB_COLOR_COUNT || source_color > TAB_COLOR_COUNT
        || grid_left < 0 || left < grid_left || right <= left || target_left < grid_left
        || target_right <= target_left || float(right) > start || float(target_right) > start)
        return no_record();

    BarRecord r;
    r.valid = true;
    r.color = color;
    r.source_color = source_color;
    r.progress = float(colors >> 8) / 31.0;
    r.visible = float2(float(left), float(right));
    r.target = float2(float(target_left), float(target_right));
    r.grid_left = float(grid_left);
    r.row_height = float(row_height);
    r.start = start;
    r.right_end = right_end;
    return r;
}

public float4 fragment_main(float4 color, KittyTextures t, uniform KittyCustomShaderData d) {
    float2 pixel = 1.0 / float2(d.viewport_size_pixels);
    float viewport_width = float(d.viewport_size_pixels.x);
    // The tab bar sits either below the central area (tab_bar_edge bottom)
    // or above it (tab_bar_edge top). With no tab bar the central area is
    // the whole viewport and nothing below passes this test.
    bool at_bottom = d.central_area.y > 0.5 * pixel.y;
    float central_top = d.central_area.y + d.central_area.w;
    if (at_bottom ? t.pos.y >= d.central_area.y : t.pos.y < central_top) return color;

    // The bar row touches the central area (inner tab_bar_margin_height 0).
    float dir = at_bottom ? -1.0 : 1.0;
    float edge = at_bottom ? d.central_area.y : central_top;
    float edge_y = edge + dir * 0.5 * pixel.y;
    BarRecord bar = find_record(t.backbuffer, pixel, viewport_width, edge_y, dir);
    // No record (crowded bar, inner margin set): keep kitty's own square
    // highlight rather than guessing the tab edges from pixels.
    if (!bar.valid) return color;

    // Distance from the central area in pixels; beyond the row is the outer
    // margin, which is left alone.
    float row_y = (t.pos.y - edge) * dir / pixel.y;
    if (row_y >= bar.row_height) return color;

    // Blank bar background has the effective background_opacity: read it
    // from the right margin, or from the outer margin when there is none.
    float background_alpha = 1.0;
    if (bar.right_end <= viewport_width - 1.0) {
        background_alpha = t.backbuffer.Sample(float2(1.0 - 0.5 * pixel.x, edge_y)).a;
    } else {
        float outer = (at_bottom ? d.central_area.y : 1.0 - central_top) / pixel.y - bar.row_height;
        if (outer >= 1.0)
            background_alpha = t.backbuffer.Sample(
                float2(0.5, edge + dir * (bar.row_height + 0.5 * outer) * pixel.y)).a;
    }
    background_alpha = saturate(background_alpha);

    float x = t.pos.x / pixel.x;
    float3 background = d.background.rgb;
    // Margins, spare pixels and the record cells show plain background; kitty
    // can also extend the first tab's fill into the left margin.
    if (x < bar.grid_left || x >= bar.start) return float4(background, background_alpha);

    CornerSamples corners = sample_corners(row_y, bar.row_height);
    float3 highlight = lerp(tab_highlight(bar.source_color), tab_highlight(bar.color), bar.progress);
    return paint_slide(color, x, corners, background, background_alpha, highlight, bar.color,
                       bar.visible, bar.target);
}
