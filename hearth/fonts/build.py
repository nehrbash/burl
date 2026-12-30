"""Subset Burl's fonts; `icons` also prints (NAME . CODEPOINT) for each icon.

Usage: guix shell python python-fonttools -- python3 -I build.py KIND SOURCE OUT_DIR
  icons    MaterialSymbolsRounded.ttf
  numerals Cinzel-Black.ttf
  text     the directory of font-iosevka's and font-iosevka-aile's .ttc files
"""
import sys

from fontTools import subset
from fontTools.ttLib import TTCollection, TTFont
from fontTools.varLib.instancer import instantiateVariableFont

ICONS = """
battery_0_bar battery_1_bar battery_2_bar battery_3_bar battery_4_bar battery_5_bar
battery_6_bar battery_full battery_charging_20 battery_charging_30 battery_charging_50
battery_charging_60 battery_charging_80 battery_charging_90 battery_charging_full
balance energy_savings_leaf rocket_launch
bluetooth bluetooth_connected bluetooth_disabled headphones speaker smartphone mouse keyboard
cable wifi_off wifi_find network_wifi network_wifi_1_bar network_wifi_2_bar network_wifi_3_bar
signal_wifi_0_bar
no_sound volume_up volume_down volume_mute mic mic_off
calendar_month schedule sync sync_problem sync_disabled usb
keyboard_capslock_badge looks_one star forum music_cast checklist monitor_heart
account_tree add add_task air album animated_images apps archive arrow_back
arrow_circle_up art_track artist backspace battery_android_alert battery_android_frame_1
battery_android_frame_2 bedtime block bluetooth_searching bolt bookmark bookmark_add
bookmarks brightness_1 brightness_2 brightness_3 brightness_4 brightness_5 brightness_6
brightness_7 broken_image build cached call cancel capture casino category
center_focus_strong chat check check_circle chevron_left chevron_right
cleaning_services clear clear_all clear_day clock_arrow_up close cloud cloud_alert
cloud_sync cloudy_snowing code coffee colors comment commit content_copy content_paste
dangerous dark_mode dashboard deck delete delete_forever deployed_code deployed_code_alert
description desktop_windows devices devices_other dns do_not_disturb_off
do_not_disturb_on dock dock_to_bottom dock_to_right done downhill_skiing download
downloading draw edit eject email equalizer error event exit_to_app expand_less
expand_more favorite filter foggy folder folder_copy folder_open folder_special fullscreen
gif globe gradient grid_view group hard_drive headset height help help_outline hide
hide_image history home hub image info input inventory join keep key
keyboard_arrow_right keyboard_capslock keyboard_double_arrow_down label lan language
layers library_music light light_mode link link_off list local_cafe location_on
location_searching lock logout loop lyrics mail map memory memory_alt menu message mobile
monitor more_vert movie_off music_note music_off no_photography notifications
notifications_active notifications_off opacity open_in_new output overview package
page_header palette partly_cloudy_day passkey pause pause_circle percent person person_add
phone photo_library picture_in_picture_center pin pip play_arrow play_circle play_pause
potted_plant power power_off power_settings_new preview progress_activity queue_music
radio radio_button_unchecked rainy refresh release_alert remove repeat repeat_one reply
report resize restart_alt resume rounded_corner route rule rule_settings save scale scan
scan_delete screen_record screenshot screenshot_monitor screenshot_region search security
select select_to_speak select_window sentiment_sad settings settings_alert
settings_ethernet share shuffle signal_cellular_alt signal_wifi_off skip_next
skip_previous sleep snowing_heavy source speed splitscreen_right sports_esports start stop
stop_circle storage style swap_vert tab tag target task terminal thermometer thermostat
thunderstorm timer timer_1 timer_off title today toolbar tooltip transform travel_explore
tune tv unfold_less unfold_more update upload video_library videocam wallpaper warning
watch water_drop waving_hand wb_twilight web web_asset web_asset_off widgets width wifi
window work work_off workspaces
""".split()


# Latin, Greek, Cyrillic, punctuation, arrows, mathematics and symbols.
TEXT = [*range(0x20, 0x530), *range(0x1E00, 0x2000), *range(0x2000, 0x2C00), 0xFFFD]
TEXT_FACES = {
    "IosevkaAile": ("Iosevka Aile", ("Regular", "Medium", "SemiBold", "Bold")),
    "Iosevka": ("Iosevka", ("Regular", "Bold")),
}


def rename(font, family, style="Regular"):
    for record in list(font["name"].names):
        if record.nameID in (1, 3, 4, 6, 16, 17, 21, 22, 25):
            font["name"].removeNames(nameID=record.nameID)
    full = family if style == "Regular" else f"{family} {style}"
    for name_id, value in ((1, family), (2, style), (3, full), (4, full),
                           (6, full.replace(" ", ""))):
        font["name"].setName(value, name_id, 3, 1, 0x409)


def write(font, family, codepoints, path, style="Regular", features=("kern",)):
    options = subset.Options()
    options.name_IDs = [0, 1, 2, 3, 4, 6, 13, 14]
    options.layout_features = list(features)
    options.notdef_outline = True
    options.hinting = False
    subsetter = subset.Subsetter(options)
    subsetter.populate(unicodes=codepoints)
    subsetter.subset(font)
    rename(font, family, style)
    font.save(path)


def icon_codepoints(font):
    letters = {glyph: chr(code) for code, glyph in font.getBestCmap().items() if code < 128}
    codes = {glyph: code for code, glyph in font.getBestCmap().items() if code >= 0xE000}
    found = {}
    for lookup in font["GSUB"].table.LookupList.Lookup:
        for table in lookup.SubTable:
            table = getattr(table, "ExtSubTable", table)
            for first, ligatures in getattr(table, "ligatures", {}).items():
                for ligature in ligatures:
                    parts = [first, *ligature.Component]
                    if ligature.LigGlyph in codes and all(part in letters for part in parts):
                        found["".join(letters[part] for part in parts)] = codes[ligature.LigGlyph]
    return {name: found[name] for name in ICONS}


kind, source, out = sys.argv[1:4]
if kind == "icons":
    icons = icon_codepoints(TTFont(source))
    for fill, family in ((0, "Burl Icons"), (1, "Burl Icons Filled")):
        font = instantiateVariableFont(
            TTFont(source), {"FILL": fill, "GRAD": -25, "opsz": 20, "wght": 400})
        write(font, family, icons.values(), f"{out}/{family.replace(' ', '')}.ttf")
    for name, code in sorted(icons.items()):
        print(f'    ("{name}" . #x{code:x})')
elif kind == "numerals":
    write(TTFont(source), "Burl Numerals", map(ord, "IVXLCDM"), f"{out}/BurlNumerals.ttf")
elif kind == "text":
    for file, (family, styles) in TEXT_FACES.items():
        for style in styles:
            # The first face of each collection is the upright one.
            font = TTCollection(f"{source}/{file}-{style}.ttc").fonts[0]
            write(font, family, TEXT, f"{out}/{file}-{style}.ttf", style,
                  ("ccmp", "kern", "locl", "mark", "mkmk"))
else:
    sys.exit(__doc__)
