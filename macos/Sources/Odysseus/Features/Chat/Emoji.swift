import Foundation

/// `:shortcode:` → emoji, generated from static/js/emojiShortcodes.js (GitHub names plus
/// common aliases), and the reverse for the "Text emojis" Appearance toggle.
enum Emoji {
    static let shortcodes: [String: String] = [
        "+1": "👍", "-1": "👎", "100": "💯", "1st_place_medal": "🥇", "2nd_place_medal": "🥈", "3rd_place_medal": "🥉",
        "alarm_clock": "⏰", "alien": "👽", "anger": "💢", "angry": "😠", "anguished": "😧", "apple": "🍎",
        "arrow_down": "⬇️", "arrow_left": "⬅️", "arrow_lower_left": "↙️", "arrow_lower_right": "↘️",
        "arrow_right": "➡️", "arrow_right_hook": "↪️", "arrow_up": "⬆️", "arrow_upper_left": "↖️",
        "arrow_upper_right": "↗️", "arrows_clockwise": "🔃", "arrows_counterclockwise": "🔄", "astonished": "😲",
        "baby": "👶", "balloon": "🎈", "ballot_box_with_check": "☑️", "banana": "🍌", "bar_chart": "📊", "bear": "🐻",
        "bee": "🐝", "beer": "🍺", "bell": "🔔", "bird": "🐦", "black_circle": "⚫", "black_flag": "🏴", "black_heart": "🖤",
        "blue_heart": "💙", "blueberries": "🫐", "blush": "😊", "book": "📖", "books": "📚", "boom": "💥", "boy": "👦",
        "brain": "🧠", "broken_heart": "💔", "brown_circle": "🟤", "brown_heart": "🤎", "bug": "🐛", "bulb": "💡",
        "bullseye": "🎯", "butterfly": "🦋", "call_me_hand": "🤙", "camera": "📷", "camera_flash": "📸", "cat": "🐱",
        "chart_with_downwards_trend": "📉", "chart_with_upwards_trend": "📈", "check_mark": "✔️", "checkered_flag": "🏁",
        "cherry_blossom": "🌸", "chicken": "🐔", "clap": "👏", "clapper": "🎬", "clapping_hands": "👏", "cloud": "☁️",
        "clown_face": "🤡", "coffee": "☕", "cold_face": "🥶", "cold_sweat": "😰", "collision": "💥", "computer": "💻",
        "confetti_ball": "🎊", "confounded": "😖", "confused": "😕", "copyright": "©️", "cow": "🐮",
        "cowboy_hat_face": "🤠", "crab": "🦀", "cross_mark": "❌", "crossed_fingers": "🤞", "crown": "👑", "cry": "😢",
        "crying_cat_face": "😿", "cupid": "💘", "cursing_face": "🤬", "dart": "🎯", "dash": "💨", "deciduous_tree": "🌳",
        "desktop_computer": "🖥️", "disappointed": "😞", "disappointed_relieved": "😥", "dizzy": "💫", "dizzy_face": "😵",
        "dog": "🐶", "donut": "🍩", "doughnut": "🍩", "drooling_face": "🤤", "duck": "🦆", "eagle": "🦅",
        "earth_africa": "🌍", "earth_americas": "🌎", "earth_asia": "🌏", "evergreen_tree": "🌲", "exclamation": "❗",
        "exploding_head": "🤯", "expressionless": "😑", "eye": "👁️", "eyes": "👀", "face_with_head_bandage": "🤕",
        "face_with_rolling_eyes": "🙄", "face_with_thermometer": "🤒", "facepunch": "👊", "fearful": "😨", "fire": "🔥",
        "fist": "✊", "fist_left": "🤛", "fist_oncoming": "👊", "fist_raised": "✊", "fist_right": "🤜", "flame": "🔥",
        "flexed_biceps": "💪", "flushed": "😳", "folded_hands": "🙏", "four_leaf_clover": "🍀", "fox_face": "🦊",
        "fries": "🍟", "frog": "🐸", "frowning": "😦", "frowning_face": "☹️", "fu": "🖕", "game_die": "🎲", "gear": "⚙️",
        "gem": "💎", "ghost": "👻", "gift": "🎁", "gift_heart": "💝", "girl": "👧", "globe_with_meridians": "🌐",
        "glowing_star": "🌟", "graduation_cap": "🎓", "grapes": "🍇", "green_apple": "🍏", "green_circle": "🟢",
        "green_heart": "💚", "grey_exclamation": "❕", "grey_question": "❔", "grimacing": "😬", "grin": "😁",
        "grinning": "😀", "grinning_face": "😀", "hamburger": "🍔", "hammer": "🔨", "hamster": "🐹", "hand": "✋",
        "hand_over_mouth": "🤭", "handshake": "🤝", "hankey": "💩", "headphones": "🎧", "hear_no_evil": "🙉",
        "heart": "❤️", "heart_decoration": "💟", "heart_eyes": "😍", "heart_eyes_cat": "😻", "heart_eyes_face": "😍",
        "heart_on_fire": "❤️‍🔥", "heartbeat": "💓", "heartpulse": "💗", "heavy_check_mark": "✔️",
        "heavy_division_sign": "➗", "heavy_exclamation_mark": "❗", "heavy_heart_exclamation": "❣️",
        "heavy_minus_sign": "➖", "heavy_multiplication_x": "✖️", "heavy_plus_sign": "➕", "hibiscus": "🌺",
        "honeybee": "🐝", "horse": "🐴", "hot_face": "🥵", "hourglass": "⌛", "hourglass_flowing_sand": "⏳",
        "hugging_face": "🤗", "hugs": "🤗", "hundred": "💯", "hushed": "😯", "imp": "👿", "infinity": "♾️",
        "innocent": "😇", "iphone": "📱", "japanese_goblin": "👺", "japanese_ogre": "👹", "jigsaw": "🧩", "joy": "😂",
        "joy_cat": "😹", "key": "🔑", "kissing": "😗", "kissing_cat": "😽", "kissing_closed_eyes": "😚",
        "kissing_heart": "😘", "kissing_smiling_eyes": "😙", "koala": "🐨", "lady_beetle": "🐞", "laptop": "💻",
        "large_blue_circle": "🔵", "laughing": "😆", "leftwards_arrow_with_hook": "↩️", "lemon": "🍋", "light_bulb": "💡",
        "lightning": "⚡", "link": "🔗", "lion": "🦁", "lock": "🔒", "loudspeaker": "📢", "love_you_gesture": "🤟",
        "lying_face": "🤥", "mag": "🔍", "mag_right": "🔎", "magnet": "🧲", "man": "👨", "mask": "😷", "medal_sports": "🏅",
        "mega": "📣", "megaphone": "📣", "memo": "📝", "metal": "🤘", "mic": "🎤", "microphone": "🎤", "microscope": "🔬",
        "middle_finger": "🖕", "mobile_phone": "📱", "money_mouth_face": "🤑", "monkey_face": "🐵", "monocle_face": "🧐",
        "mortar_board": "🎓", "mouse": "🐭", "muscle": "💪", "musical_note": "🎵", "musical_notes": "🎶", "nail_care": "💅",
        "nauseated_face": "🤢", "negative_squared_cross_mark": "❎", "nerd_face": "🤓", "neutral_face": "😐",
        "no_bell": "🔕", "no_entry": "⛔", "no_entry_sign": "🚫", "no_mouth": "😶", "notes": "🎶", "nut_and_bolt": "🔩",
        "ocean": "🌊", "octopus": "🐙", "ok_hand": "👌", "older_man": "👴", "older_woman": "👵", "open_book": "📖",
        "open_hands": "👐", "open_mouth": "😮", "orange_circle": "🟠", "orange_heart": "🧡", "owl": "🦉",
        "page_facing_up": "📄", "palms_up_together": "🤲", "panda_face": "🐼", "paperclip": "📎", "partly_sunny": "⛅",
        "party_popper": "🎉", "partying_face": "🥳", "peach": "🍑", "pear": "🍐", "pencil": "📝", "pencil2": "✏️",
        "penguin": "🐧", "pensive": "😔", "persevere": "😣", "pig": "🐷", "pinched_fingers": "🤌", "pinching_hand": "🤏",
        "pizza": "🍕", "pleading_face": "🥺", "point_down": "👇", "point_left": "👈", "point_right": "👉",
        "point_up": "☝️", "point_up_2": "👆", "poop": "💩", "pout": "😡", "pouting_cat": "😾", "pouting_face": "😡",
        "pray": "🙏", "punch": "👊", "purple_circle": "🟣", "purple_heart": "💜", "pushpin": "📌", "question": "❓",
        "rabbit": "🐰", "rage": "😡", "rainbow": "🌈", "raised_back_of_hand": "🤚", "raised_eyebrow": "🤨",
        "raised_hand": "✋", "raised_hand_with_fingers_splayed": "🖐️", "raised_hands": "🙌", "recycle": "♻️",
        "red_circle": "🔴", "red_heart": "❤️", "registered": "®️", "relieved": "😌", "revolving_hearts": "💞",
        "robot": "🤖", "robot_face": "🤖", "rocket": "🚀", "rofl": "🤣", "roll_eyes": "🙄",
        "rolling_on_the_floor_laughing": "🤣", "rose": "🌹", "round_pushpin": "📍", "satisfied": "😆", "scream": "😱",
        "scream_cat": "🙀", "see_no_evil": "🙈", "seedling": "🌱", "selfie": "🤳", "shark": "🦈", "shit": "💩",
        "shushing_face": "🤫", "skull": "💀", "skull_and_crossbones": "☠️", "sleeping": "😴", "sleepy": "😪",
        "slight_smile": "🙂", "slightly_frowning_face": "🙁", "slightly_smiling_face": "🙂", "smile": "😄",
        "smile_cat": "😸", "smiley": "😃", "smiley_cat": "😺", "smiley_face": "😃", "smiling_face_with_smiling_eyes": "😊",
        "smiling_face_with_three_hearts": "🥰", "smiling_imp": "😈", "smirk": "😏", "smirk_cat": "😼", "smirk_face": "😏",
        "snail": "🐌", "snake": "🐍", "sneezing_face": "🤧", "snowflake": "❄️", "sob": "😭", "space_invader": "👾",
        "sparkles": "✨", "sparkling_heart": "💖", "speak_no_evil": "🙊", "speech_balloon": "💬", "star": "⭐",
        "star2": "🌟", "star_struck": "🤩", "strawberry": "🍓", "stuck_out_tongue": "😛",
        "stuck_out_tongue_closed_eyes": "😝", "stuck_out_tongue_winking_eye": "😜", "sun": "☀️", "sunflower": "🌻",
        "sunglasses": "😎", "sunny": "☀️", "sushi": "🍣", "sweat": "😓", "sweat_drops": "💦", "sweat_smile": "😅",
        "taco": "🌮", "tada": "🎉", "tangerine": "🍊", "telephone": "☎️", "test_tube": "🧪", "thinking": "🤔",
        "thinking_face": "🤔", "thought_balloon": "💭", "thumbdown": "👎", "thumbs_down": "👎", "thumbs_up": "👍",
        "thumbsdown": "👎", "thumbsup": "👍", "thumbup": "👍", "tiger": "🐯", "tired_face": "😫", "tm": "™️",
        "triangular_flag_on_post": "🚩", "triumph": "😤", "trophy": "🏆", "tropical_fish": "🐠", "tulip": "🌷",
        "turtle": "🐢", "tv": "📺", "two_hearts": "💕", "unamused": "😒", "unicorn": "🦄", "unlock": "🔓",
        "upside_down": "🙃", "upside_down_face": "🙃", "v": "✌️", "victory_hand": "✌️", "vomiting_face": "🤮",
        "vulcan_salute": "🖖", "warning": "⚠️", "watermelon": "🍉", "wave": "👋", "wave_hand": "👋", "weary": "😩",
        "whale": "🐳", "white_check_mark": "✅", "white_circle": "⚪", "white_flag": "🏳️", "white_heart": "🤍",
        "wine_glass": "🍷", "wink": "😉", "winking_face": "😉", "wolf": "🐺", "woman": "👩", "woozy_face": "🥴",
        "worried": "😟", "wrench": "🔧", "writing_hand": "✍️", "x": "❌", "yawning_face": "🥱", "yellow_circle": "🟡",
        "yellow_heart": "💛", "yum": "😋", "zany_face": "🤪", "zap": "⚡", "zipper_mouth_face": "🤐", "zzz": "💤",
    ]

    /// Emoji → the shortest shortcode naming it.
    static let names: [String: String] = shortcodes.reduce(into: [:]) { out, kv in
        if let cur = out[kv.value], cur.count <= kv.key.count { return }
        out[kv.value] = kv.key
    }

    /// `:fire:` → 🔥 for known names standing on their own, never inside `code` or glued
    /// to a word ("1:100:2", "10:30:45" stay as typed). emojiShortcodes.js:414-454.
    static func expand(_ text: String) -> String {
        guard text.contains(":") else { return text }
        let chars = Array(text)
        var out = ""
        var i = 0, inCode = false
        func wordish(_ c: Character?) -> Bool { c.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") } ?? false }
        while i < chars.count {
            let c = chars[i]
            if c == "`" { inCode.toggle() }
            if c == ":", !inCode, !wordish(i > 0 ? chars[i - 1] : nil) {
                var j = i + 1
                while j < chars.count, j - i <= 41, chars[j].isASCII,
                      chars[j].isLetter || chars[j].isNumber || "_+-".contains(chars[j]) { j += 1 }
                if j < chars.count, chars[j] == ":", j > i + 1, !wordish(j + 1 < chars.count ? chars[j + 1] : nil),
                   let e = shortcodes[String(chars[(i + 1)..<j]).lowercased()] {
                    out += e
                    i = j + 1
                    continue
                }
            }
            out.append(c)
            i += 1
        }
        return out
    }

    /// The "Text emojis" Appearance toggle: each emoji becomes `:name:` (app.js:2911-2960).
    static func textify(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: isEmoji) else { return text }
        var out = ""
        for ch in text {
            guard let first = ch.unicodeScalars.first, isEmoji(first) else { out.append(ch); continue }
            let key = String(String.UnicodeScalarView(ch.unicodeScalars.filter { $0.value != 0xFE0F }))
            let name = names[String(ch)] ?? names[key]
                ?? first.properties.name.map { $0.lowercased().replacingOccurrences(of: " ", with: "_") } ?? "emoji"
            out += ":\(name):"
        }
        return out
    }

    static func isEmoji(_ s: Unicode.Scalar) -> Bool {
        s.properties.isEmojiPresentation || (s.properties.isEmoji && s.value > 0x238C)
    }
}
