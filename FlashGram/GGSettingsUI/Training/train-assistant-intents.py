"""Train and quantize a character n-gram classifier for FlashGram's settings chat."""

import base64
import math
import textwrap
import unicodedata
from collections import Counter
from pathlib import Path

BUCKETS = 512
EXAMPLES = {
    "on": [
        "включи", "увімкни", "розблокуй", "врубиш", "вруби", "запусти", "активуй", "підключи", "дозволь", "включить", "врубай",
        "активируй", "подключи", "разреши", "можно включить", "turn on", "switch on", "enable", "activate", "allow", "put on",
        "start", "could you enable", "вмикай", "вмикни", "увімкнути", "включити", "можеш активувати", "я хочу увімкнути",
        "ввімкни", "ввімкнути", "ввімкнеш", "вмикнеш", "включиш", "активуєш", "запусти мені", "поверни ефект", "залиши увімкненим",
        "щоб працювало", "хай працює", "можна запустити", "bring back", "turn back on", "leave enabled", "включишь", "оставь включённым",
        "постав", "установи", "поставь", "переключи на", "перемкни на", "хочу", "мені треба", "пожалуйста включи", "будь ласка увімкни",
        "можеш включити", "чи можеш включити", "знову включи", "поверни назад", "верни обратно", "увімкни знову", "включи обратно",
        "дай мені", "хай буде", "зроби включеним", "сделай включенным", "як включити", "please turn on", "go ahead and enable",
        "turn it on", "switch it on", "виконай", "активувати", "увімкнеш",
    ],
    "off": [
        "вимкни", "відключи", "виключи", "вимикай", "прибери", "забери", "відруби", "припини", "зупини", "выключить", "отключи",
        "выруби", "выключи", "убери", "останови", "отключить", "деактивируй", "turn off", "switch off", "disable", "stop",
        "remove", "shut off", "deactivate", "drop", "виключити", "вимкнути", "не показуй", "прибрати", "заблокуй", "вимкнеш",
        "виключиш", "відключиш", "прибери мені", "не відображай", "погаси", "погасити", "погасиш", "вигаси", "гаси", "погаси вже",
        "погаси мені", "залиши вимкненим", "щоб не працювало", "хай не працює", "вимкни вже", "turn back off", "leave disabled",
        "hide", "выключишь", "оставь выключенным", "зупини анімації", "вимкни анімації", "вируби звук", "прибери сніг", "kill the",
        "kill", "пожалуйста выключи", "будь ласка вимкни", "можеш вимкнути", "чи можеш вимкнути", "прибери зовсім", "убери совсем",
        "скасуй", "отмени", "cancel", "вимкни зовсім", "сховай", "приховай", "не хочу більше", "більше не треба", "досить",
        "харэ", "погаси світло", "згаси", "згасити", "виключи нафіг", "вырублю", "вырубай", "вырубить", "погаси іскри", "вируби",
        "унічтожь", "прибери повністю", "off", "kill it", "выключи его",
    ],
    "down": [
        "зменш", "приглуши", "зменшити", "послаб", "приглушити", "скрути", "понизь", "трохи зменш", "уменьши", "уменьшить",
        "понизить", "приглушить", "ослабь", "сбавь", "сделай слабее", "turn down", "decrease", "reduce", "lower", "dim",
        "dial down", "decrease the", "tone down", "поменше", "зроби тихіше", "зроби слабше", "зроби менш яскравими", "хочу слабше",
        "зменши", "стиши", "зменш трохи", "ледь приглуши", "хай будуть тихіші", "скрути трошки", "make slightly lower", "soften",
        "послабее", "приглуши немного", "тихіше", "тише", "потішай", "нижче", "ниже", "менше", "меньше", "слабше", "слабее",
        "трохи тихіше", "трохи менше", "не так голосно", "не так яскраво", "не так гучно", "знизь", "опусти", "убавь", "збав",
        "потише", "поменьше", "чуть тише", "quieter", "less", "a bit less", "lower it", "drop the volume", "reduce it", "make it quieter",
        "not so loud", "not so bright", "bring it down", "зменш гучність", "зменш яскравість", "приглуши звук", "опусти трохи",
    ],
    "up": [
        "збільши", "збільш", "підсиль", "посиль", "додай більше", "підніми", "підкрути", "збільшити", "увеличь", "увеличить",
        "прибавь", "усиль", "подними", "повысь", "усилить", "сделай сильнее", "turn up", "increase", "raise", "boost", "brighten",
        "dial up", "intensify", "побільше", "зроби сильніше", "зроби яскравіше", "додай сили", "підкрути сильніше", "підсиль трохи",
        "ще гучніше", "зроби більш яскравими", "хай будуть густіші", "make slightly brighter", "make louder", "чуть ярче",
        "добавь немного", "гучніше", "громче", "яскравіше", "ярче", "сильніше", "сильнее", "більше", "больше", "вище", "выше",
        "додай", "добавь", "підвищ", "погромче", "побольше", "чуть громче", "louder", "more", "brighter", "higher", "bump it up",
        "a bit more", "crank it up", "make it louder", "turn it up", "max it out", "на максимум", "до максимуму",
    ],
    "greeting": [
        "привіт", "привітик", "добрий день", "вітаю", "здоров", "здоровенькі були", "привет", "приветик", "здравствуйте",
        "добрый день", "доброе утро", "здравствуй", "hi", "hello", "hey", "hi there", "good morning", "good evening", "доброго дня",
        "доброї ночі", "добрий ранок", "доброго вечора", "хай", "здоров був", "добрый вечер", "приветствую", "hello there",
        "good afternoon", "yo", "what's up", "howdy", "hey there", "добрий вечір", "привіт асистент", "привет ассистент",
    ],
    "help": [
        "допоможи", "що ти вмієш", "шо ти вмієш", "що можна тут робити", "як ти працюєш", "покажи команди", "помоги", "что ты умеешь",
        "что здесь можно делать", "как ты работаешь", "покажи команды", "help", "help me", "what can you do", "how do you work",
        "what commands can I use", "show commands", "допоможи мені", "что я могу тут делать", "що можна змінити", "які є налаштування",
        "какие есть настройки", "what settings are there", "допоможіть", "підкажи", "шо ти можеш", "що ти можеш", "на чому ти розумієшся",
        "як це працює", "could you help me", "can you help me", "need help", "what can i do here",
    ],
    "unknown": [
        "я думаю", "до речі", "як налаштувати", "чому", "не вимикай", "чи можна", "будь ласка", "как настроить", "почему",
        "не отключай", "мне нравится", "нужен ли", "это", "посоветуй", "how to", "how can I", "don't turn", "what if", "why",
        "should I", "do you know", "can you", "open", "show", "find", "search", "знайди", "відкрий", "покажи", "найди", "открой",
        "зміни", "постав", "измени", "change", "set", "weather", "погода", "я хочу", "як мені", "чи можливо", "не треба нічого",
        "тільки покажи", "як виглядає", "що станеться", "які налаштування", "чи увімкнено", "чому вимкнено", "де ввімкнути",
        "не вмикай", "не змінюй", "лиш як було", "чому так", "мені подобається", "скажи чи", "is it on", "is it turned off",
        "don't disable", "leave as it is", "какой вариант", "не меняй", "яка погода", "яка температура", "розкажи анекдот",
        "анекдот", "пожартуй", "пожартувати", "что за", "это что", "а це що", "що це", "котра година", "який час", "what time is it",
        "розкажи про себе", "хто ти", "who are you", "what are you", "ти хто", "наскільки", "як сильно", "повтори", "repeat",
        "ще раз",
    ],
}


def fold(text):
    return "".join(char for char in unicodedata.normalize("NFKD", text.casefold()) if not unicodedata.combining(char))


def bucket(piece):
    value = 2166136261
    for byte in piece.encode():
        value = ((value ^ byte) * 16777619) & 0xFFFFFFFF
    return value % BUCKETS


def features(text):
    indexes = set()
    words = "".join(char if char.isalnum() else " " for char in fold(text)).split()
    for word in words[:12]:
        word = "^" + word + "$"
        for length in (2, 3):
            for index in range(len(word) - length + 1):
                indexes.add(bucket(word[index:index + length]))
    return indexes


def train():
    distributions = []
    for phrases in EXAMPLES.values():
        counts = Counter(index for phrase in phrases for index in features(phrase))
        total = sum(counts.values()) + 0.45 * BUCKETS
        distributions.append([math.log((counts[bucket] + 0.45) / total) for bucket in range(BUCKETS)])
    means = [sum(values) / len(values) for values in zip(*distributions)]
    return bytes(round((value - means[slot]) * 28) & 255 for row in distributions for slot, value in enumerate(row))


def main():
    weights = base64.b64encode(train()).decode()
    path = Path(__file__).resolve().parents[1] / "Sources/Search/GGSettingsAssistantIntentWeights.swift"
    path.write_text(
        "// Generated by Training/train-assistant-intents.py.\n"
        "enum GGSettingsAssistantIntentWeights {\n"
        f"    static let bucketCount = {BUCKETS}\n"
        '    static let encoded = """\n' +
        "".join(f"    {line}\n" for line in textwrap.wrap(weights, 100)) +
        '    """\n}\n'
    )
    print(f"{len(EXAMPLES)} intents, {len(train())} bytes of quantized weights")


if __name__ == "__main__":
    main()
