#language slang 2026

import kitty_custom_shader_types;

// Horizontal corner radius in pixels at the reference 53 px tab height.
static const float CORNER_RADIUS = 24.8;
// Center the outline on the first and last tab pixels for vertical antialiasing.
static const float HIGHLIGHT_Y_INSET_PX = 0.5;
// tab_bar.py writes a record ending in the last column of the bar; see
// RECORD_SIGNATURE there. Its last GEOMETRY_CELLS cells hold the geometry, the
// cell before them the fade progress and the number of title colors, and the
// cells before that are painted in the colors the tabs were drawn with:
// COLOR_CELLS fixed ones, preceded by the inactive title colors. Geometry and
// colors come from that record, so font size, display scale, margins and the
// color theme are not hardcoded here.
static const int GEOMETRY_CELLS = 7;
static const int COLOR_CELLS = 6;
static const int MAX_TITLE_COLORS = 15;
// How far in from the right window edge to look for the record, and the
// largest cell width accepted, both in pixels.
static const int MAX_SCAN_PX = 256;
static const int MAX_CELL_WIDTH_PX = 256;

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

// A record cell painted in a plain color, as linear RGB.
float3 read_color(KittyTexture texture, float2 pixel, float x, float y) {
    return texture.Sample(float2(x * pixel.x, y)).rgb;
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

struct BarRecord {
    bool valid;
    float2 visible;    // current highlight left/right edge, px
    float2 target;     // active tab left/right edge, px
    float grid_left;   // left edge of the tab bar cell grid, px
    float row_height;  // tab bar row height, px
    float cell_width;  // px
    float start;       // left edge of the record cells, px
    float right_end;   // right edge of the cell grid, px
    float progress;    // fade from the starting to the target highlight, 0 to 1
    int title_colors;  // inactive title color cells at the start of the record
    // Colors the tabs were drawn with, linear RGB.
    float3 inactive_index;
    float3 active_title;
    float3 active_index;
    float3 source_highlight;  // highlight color the slide started from
    float3 highlight;         // highlight color of the active tab
    float3 target_title;      // title color of the active tab while inactive
};

BarRecord no_record() {
    BarRecord r;
    r.valid = false;
    r.visible = float2(0.0);
    r.target = float2(0.0);
    r.grid_left = 0.0;
    r.row_height = 0.0;
    r.cell_width = 0.0;
    r.start = 0.0;
    r.right_end = 0.0;
    r.progress = 1.0;
    r.title_colors = 0;
    r.inactive_index = float3(0.0);
    r.active_title = float3(0.0);
    r.active_index = float3(0.0);
    r.source_highlight = float3(0.0);
    r.highlight = float3(0.0);
    r.target_title = float3(0.0);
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
    float geometry = right_end - float(GEOMETRY_CELLS) * cw;
    if (geometry < 0.0) return no_record();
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

    int control = read_marker(tex, pixel, geometry - 0.5 * cw, edge_y, 2);
    int title_colors = control >> 5;
    float start = geometry - float(1 + COLOR_CELLS + title_colors) * cw;
    if (control < 0 || title_colors > MAX_TITLE_COLORS || start < 0.0) return no_record();

    float center = geometry + 0.5 * cw;
    int left = read_marker(tex, pixel, center, edge_y, 1);
    int right = read_marker(tex, pixel, center + cw, edge_y, 2);
    int target_left = read_marker(tex, pixel, center + 2.0 * cw, edge_y, 3);
    int target_right = read_marker(tex, pixel, center + 3.0 * cw, edge_y, 2);
    int grid_left = read_marker(tex, pixel, center + 4.0 * cw, edge_y, 2);
    if (grid_left < 0 || left < grid_left || right <= left || target_left < grid_left
        || target_right <= target_left || float(right) > start || float(target_right) > start)
        return no_record();

    BarRecord r;
    r.valid = true;
    r.visible = float2(float(left), float(right));
    r.target = float2(float(target_left), float(target_right));
    r.grid_left = float(grid_left);
    r.row_height = float(row_height);
    r.cell_width = cw;
    r.start = start;
    r.right_end = right_end;
    r.progress = float(control & 31) / 31.0;
    r.title_colors = title_colors;
    float colors = geometry - (float(COLOR_CELLS) + 0.5) * cw;  // first fixed color cell
    r.inactive_index = read_color(tex, pixel, colors, edge_y);
    r.active_title = read_color(tex, pixel, colors + cw, edge_y);
    r.active_index = read_color(tex, pixel, colors + 2.0 * cw, edge_y);
    r.source_highlight = read_color(tex, pixel, colors + 3.0 * cw, edge_y);
    r.highlight = read_color(tex, pixel, colors + 4.0 * cw, edge_y);
    r.target_title = read_color(tex, pixel, colors + 5.0 * cw, edge_y);
    return r;
}

// background_alpha is the alpha of the translucent default background
// (background_opacity); the active tab fill is opaque.
float4 paint_slide(float4 color, float x, CornerSamples corners, float3 background,
                   float background_alpha, BarRecord bar, KittyTexture tex, float2 pixel,
                   float edge_y) {
    bool under_target = x >= bar.target.x && x < bar.target.y;
    float distance_to_side = min(x - bar.visible.x, bar.visible.y - x);
    if (!under_target && distance_to_side < 0.0) return color;

    float4 coverage = corners.coverage * saturate(distance_to_side - corners.insets + 0.5);
    float fill = dot(coverage, float4(0.25));
    float3 highlight = lerp(bar.source_highlight, bar.highlight, bar.progress);
    float4 new_background = over(highlight, fill, background, background_alpha);

    // Recover text coverage from the colors kitty drew the labels in and
    // composite it in place over the moving fill. The labels never translate.
    // kitty drew the active tab over its own highlight; elsewhere the title
    // can be in any of the inactive title colors, so the best fitting one is
    // taken.
    float3 original_background = under_target ? bar.highlight : background;
    Ink none = { float3(0.0), 0.0, 1e9, false };
    Ink ink;
    float3 inactive_title;
    if (under_target) {
        ink = fit_ink(color.rgb, original_background, bar.active_index, true, none);
        ink = fit_ink(color.rgb, original_background, bar.active_title, false, ink);
        inactive_title = bar.target_title;
    } else {
        ink = fit_ink(color.rgb, original_background, bar.inactive_index, true, none);
        for (int i = 0; i < MAX_TITLE_COLORS; ++i) {
            if (i >= bar.title_colors) break;
            float3 title = read_color(tex, pixel, bar.start + (float(i) + 0.5) * bar.cell_width, edge_y);
            ink = fit_ink(color.rgb, original_background, title, false, ink);
        }
        inactive_title = ink.color;
    }
    float3 text = ink.number ? lerp(bar.inactive_index, bar.active_index, fill)
                             : lerp(inactive_title, bar.active_title, fill);
    // kitty composites text premultiplied over the translucent background, so
    // the straight-alpha blend weight is coverage / alpha: scale it back.
    return over(text, ink.coverage * color.a, new_background.rgb, new_background.a);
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
    return paint_slide(color, x, corners, background, background_alpha, bar, t.backbuffer, pixel,
                       edge_y);
}
