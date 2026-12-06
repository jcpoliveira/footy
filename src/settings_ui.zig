//! Builds the controls for a model's settings from its `Engine.settings`:
//! pop-up menus for choices (filtered by another choice when declared),
//! sliders with a value label, an "Advanced" disclosure and a test button.
//! Every change goes straight to the model's settings store. Main thread only.

const std = @import("std");
const objc = @import("objc.zig");
const ui = @import("ui.zig");
const engine_mod = @import("engine.zig");
const model_settings = @import("model_settings.zig");
const speech = @import("speech.zig");

const Id = objc.Id;
const Sel = objc.Sel;
const send = objc.send;
const nsString = objc.nsString;
const A = ui.Autoresize;
const max = engine_mod.max_settings;

const NSButtonTypePushOnPushOff: objc.NSUInteger = 1;
const NSBezelStyleDisclosure: objc.NSUInteger = 5;
const NSControlStateValueOn: objc.NSInteger = 1;
const header_item: isize = -1;
const max_popup_items = 96;

const reload_note = "Changing this reloads the model (about half a second) before the next read.";

var store: *model_settings.Store = undefined;
var controller: ?Id = null;
var controls: [max]Id = undefined;
var value_labels: [max]?Id = @splat(null);
/// Per choice setting: pop-up item index -> option index, or `header_item`.
var popup_items: [max][max_popup_items]isize = undefined;
var popup_item_counts: [max]usize = @splat(0);
var advanced_views: [3 * max + 1]Id = undefined;
var advanced_view_count: usize = 0;
var disclosure: Id = undefined;
extern var NSForegroundColorAttributeName: Id;
extern var NSFontAttributeName: Id;

const label_width: objc.CGFloat = 180;
const row_height: objc.CGFloat = 30;

/// Adds the settings of `settings_store`'s engine to `page`.
/// Call again (on an emptied view) to show another model's settings.
pub fn build(page: Id, settings_store: *model_settings.Store) void {
    store = settings_store;
    const engine = store.engine;
    if (controller == null) {
        _ = objc.defineClass("FootyModelSettingsController", "NSObject", .{
            .{ "choiceChanged:", "v@:@", &choiceChanged },
            .{ "sliderChanged:", "v@:@", &sliderChanged },
            .{ "toggleAdvanced:", "v@:@", &toggleAdvanced },
            .{ "advancedTitleClicked:", "v@:@", &advancedTitleClicked },
            .{ "testVoice:", "v@:@", &testVoice },
        });
        controller = objc.new("FootyModelSettingsController");
    }
    value_labels = @splat(null);
    popup_item_counts = @splat(0);
    advanced_view_count = 0;

    const m = ui.margin;
    var y: objc.CGFloat = 0;
    const title = objc.concat(.{ nsString(engine.name), nsString(" settings") });
    ui.add(page, ui.label(title, ui.boldFont(13)), ui.rect(m, y, ui.page_width - 2 * m, 18), A.width | A.max_y);
    y += 28;

    for (engine.settings, 0..) |setting, i| {
        if (setting.advanced) continue;
        addRow(page, i, y);
        y += row_height;
    }

    const test_button = ui.button("NSButton", nsString("▶ Test voice"), controller, "testVoice:");
    ui.add(page, test_button, ui.rect(m + label_width, y + 2, 130, 32), A.max_x | A.max_y);
    send(void, test_button, "release", .{});
    y += 42;

    disclosure = ui.button("NSButton", nsString(""), controller, "toggleAdvanced:");
    send(void, disclosure, "setButtonType:", .{NSButtonTypePushOnPushOff});
    send(void, disclosure, "setBezelStyle:", .{NSBezelStyleDisclosure});
    ui.add(page, disclosure, ui.rect(m - 4, y, 20, 20), A.max_x | A.max_y);
    send(void, disclosure, "release", .{});
    // The title is a borderless button too, so clicking "Advanced" toggles like the arrow.
    const title_button = ui.button("NSButton", nsString("Advanced"), controller, "advancedTitleClicked:");
    send(void, title_button, "setBordered:", .{objc.NO});
    // Borderless buttons draw their title dimmed; use the regular label look.
    const attributes = send(Id, objc.class("NSMutableDictionary"), "dictionary", .{});
    send(void, attributes, "setObject:forKey:", .{ ui.color("labelColor"), NSForegroundColorAttributeName });
    send(void, attributes, "setObject:forKey:", .{ ui.systemFont(13), NSFontAttributeName });
    const advanced_title = send(Id, send(Id, objc.class("NSAttributedString"), "alloc", .{}), "initWithString:attributes:", .{ nsString("Advanced"), attributes });
    send(void, title_button, "setAttributedTitle:", .{advanced_title});
    send(void, advanced_title, "release", .{});
    ui.add(page, title_button, ui.rect(m + 16, y + 1, 72, 18), A.max_x | A.max_y);
    send(void, title_button, "release", .{});
    y += 28;

    for (engine.settings, 0..) |setting, i| {
        if (!setting.advanced) continue;
        addRow(page, i, y);
        y += row_height;
    }
    const note = ui.label(nsString("Advanced changes reload the model before the next read."), ui.systemFont(11));
    send(void, note, "setTextColor:", .{ui.color("secondaryLabelColor")});
    ui.add(page, note, ui.rect(m, y + 2, ui.page_width - 2 * m, 16), A.width | A.max_y);
    rememberAdvanced(note);

    setAdvancedHidden(true);
}

fn addRow(page: Id, index: usize, y: objc.CGFloat) void {
    const setting = store.engine.settings[index];
    const m = ui.margin;
    const x = m + label_width;
    const label = ui.label(nsString(setting.label), ui.systemFont(13));
    ui.add(page, label, ui.rect(m, y + 5, label_width - 8, 18), A.max_x | A.max_y);

    const control = switch (setting.control) {
        .choice => blk: {
            const popup = send(Id, send(Id, objc.class("NSPopUpButton"), "alloc", .{}), "initWithFrame:pullsDown:", .{ ui.rect(0, 0, 0, 0), objc.NO });
            send(void, popup, "setAutoenablesItems:", .{objc.NO});
            send(void, popup, "setTarget:", .{controller});
            send(void, popup, "setAction:", .{objc.sel("choiceChanged:")});
            ui.add(page, popup, ui.rect(x, y, 250, 26), A.max_x | A.max_y);
            send(void, popup, "release", .{});
            break :blk popup;
        },
        .slider => |slider| blk: {
            const control = send(Id, objc.class("NSSlider"), "sliderWithValue:minValue:maxValue:target:action:", .{
                store.get(index).number, slider.min, slider.max, controller, objc.sel("sliderChanged:"),
            });
            send(void, control, "setContinuous:", .{objc.YES});
            if (slider.format == .integer) {
                send(void, control, "setNumberOfTickMarks:", .{@as(objc.NSInteger, @intFromFloat(slider.max - slider.min + 1))});
                send(void, control, "setAllowsTickMarkValuesOnly:", .{objc.YES});
            }
            ui.add(page, control, ui.rect(x, y + 2, 190, 24), A.max_x | A.max_y);
            const value_label = ui.label(nsString(""), ui.monospacedFont(12));
            ui.add(page, value_label, ui.rect(x + 198, y + 6, 60, 18), A.max_x | A.max_y);
            value_labels[index] = value_label;
            if (setting.advanced) rememberAdvanced(value_label);
            break :blk control;
        },
    };
    send(void, control, "setTag:", .{@as(objc.NSInteger, @intCast(index))});
    controls[index] = control;

    var tooltip: ?Id = if (setting.help) |help| nsString(help) else null;
    if (setting.reloads_model) tooltip = if (tooltip) |t| objc.concat(.{ t, nsString(" "), nsString(reload_note) }) else nsString(reload_note);
    if (tooltip) |t| {
        send(void, label, "setToolTip:", .{t});
        send(void, control, "setToolTip:", .{t});
    }
    if (setting.advanced) {
        rememberAdvanced(label);
        rememberAdvanced(control);
    }
    refresh(index);
}

fn rememberAdvanced(view: Id) void {
    advanced_views[advanced_view_count] = view;
    advanced_view_count += 1;
}

fn setAdvancedHidden(hidden: bool) void {
    for (advanced_views[0..advanced_view_count]) |view| send(void, view, "setHidden:", .{if (hidden) objc.YES else objc.NO});
}

/// Shows the stored value of setting `index` (and rebuilds its menu if it is a choice).
fn refresh(index: usize) void {
    switch (store.engine.settings[index].control) {
        .choice => |choice| fillPopup(index, choice),
        .slider => {
            send(void, controls[index], "setDoubleValue:", .{store.get(index).number});
            showSliderValue(index);
        },
    }
}

fn showSliderValue(index: usize) void {
    const value = store.get(index).number;
    const text = switch (store.engine.settings[index].control.slider.format) {
        .multiplier => objc.nsFormat("{d:.2}×", .{value}),
        .decimal => objc.nsFormat("{d:.2}", .{value}),
        .integer => objc.nsFormat("{d}", .{@as(i64, @intFromFloat(value))}),
    };
    send(void, value_labels[index].?, "setStringValue:", .{text});
}

fn fillPopup(index: usize, choice: engine_mod.Choice) void {
    const popup = controls[index];
    send(void, popup, "removeAllItems", .{});
    popup_item_counts[index] = 0;
    const selected = store.get(index).choice;

    const filter = if (choice.filter_by) |key| store.engine.find(key).? else null;
    const group: ?[]const u8 = if (filter) |f| store.selectedId(f) else null;
    const grouped = filter != null and engine_mod.firstInGroup(choice, group.?) == null;

    if (grouped) {
        // e.g. "Automatic": every option, under a header per group of the filter setting.
        for (store.engine.settings[filter.?].control.choice.options) |group_option| {
            if (engine_mod.firstInGroup(choice, group_option.id) == null) continue;
            addItem(index, group_option.label, header_item);
            for (choice.options, 0..) |option, i| {
                if (std.mem.eql(u8, option.group orelse "", group_option.id)) addItem(index, option.label, @intCast(i));
            }
        }
    } else {
        for (choice.options, 0..) |option, i| {
            if (group) |g| if (!std.mem.eql(u8, option.group orelse "", g)) continue;
            addItem(index, option.label, @intCast(i));
        }
    }

    for (popup_items[index][0..popup_item_counts[index]], 0..) |option, item| {
        if (option == @as(isize, @intCast(selected))) send(void, popup, "selectItemAtIndex:", .{@as(objc.NSInteger, @intCast(item))});
    }
}

fn addItem(index: usize, title: [:0]const u8, option: isize) void {
    // NSMenu keeps duplicate titles ("Dora" is both Spanish and Portuguese); NSPopUpButton's
    // addItemWithTitle: would drop the earlier one and break the item -> option mapping.
    const item = send(Id, send(Id, controls[index], "menu", .{}), "addItemWithTitle:action:keyEquivalent:", .{
        nsString(title), @as(?objc.Sel, null), nsString(""),
    });
    if (option == header_item) {
        send(void, item, "setEnabled:", .{objc.NO});
    } else if (popup_item_counts[index] > 0 and popup_items[index][0] == header_item) {
        send(void, item, "setIndentationLevel:", .{@as(objc.NSInteger, 1)});
    }
    popup_items[index][popup_item_counts[index]] = option;
    popup_item_counts[index] += 1;
}

// FootyModelSettingsController methods.

fn choiceChanged(_: Id, _: Sel, sender: ?Id) callconv(.c) void {
    const popup = sender.?;
    const index: usize = @intCast(send(objc.NSInteger, popup, "tag", .{}));
    const item: usize = @intCast(send(objc.NSInteger, popup, "indexOfSelectedItem", .{}));
    const option = popup_items[index][item];
    if (option == header_item) return;
    store.set(index, .{ .choice = @intCast(option) });
    // Other choices may be filtered by this one or have been adjusted by the store.
    for (store.engine.settings, 0..) |setting, i| {
        if (setting.control == .choice) refresh(i);
    }
}

fn sliderChanged(_: Id, _: Sel, sender: ?Id) callconv(.c) void {
    const slider = sender.?;
    const index: usize = @intCast(send(objc.NSInteger, slider, "tag", .{}));
    store.set(index, .{ .number = send(f64, slider, "doubleValue", .{}) });
    // The label shows the stored (stepped) value; the slider is left where the user drags it.
    showSliderValue(index);
}

fn advancedTitleClicked(_: Id, _: Sel, _: ?Id) callconv(.c) void {
    // Same as clicking the arrow: flips its state and sends toggleAdvanced:.
    send(void, disclosure, "performClick:", .{@as(?Id, null)});
}

fn toggleAdvanced(_: Id, _: Sel, sender: ?Id) callconv(.c) void {
    setAdvancedHidden(send(objc.NSInteger, sender.?, "state", .{}) != NSControlStateValueOn);
}

fn testVoice(_: Id, _: Sel, _: ?Id) callconv(.c) void {
    speech.speakSample();
}
