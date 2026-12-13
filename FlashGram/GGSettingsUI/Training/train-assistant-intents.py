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
        "включи", "увімкни", "розблокуй", "врубиш", "вруби", "запусти", "активуй", "підключи", "дозволь",
        "включить", "врубай", "вруби", "запусти", "активируй", "подключи", "разреши", "можно включить",
        "turn on", "switch on", "enable", "activate", "allow", "put on", "start", "could you enable",
        "вмикай", "вмикни", "увімкнути", "включити", "можеш активувати", "я хочу увімкнути",
        "ввімкни", "ввімкнути", "ввімкнеш", "вмикнеш", "включиш", "активуєш", "запусти мені",
        "поверни ефект", "залиши увімкненим", "щоб працювало", "хай працює", "можна запустити",
        "bring back", "turn back on", "leave enabled", "включишь", "оставь включённым",
    ],
    "off": [
        "вимкни", "відключи", "виключи", "вимикай", "прибери", "забери", "відруби", "припини", "зупини",
        "выключить", "отключи", "выруби", "выключи", "убери", "останови", "отключить", "деактивируй",
        "turn off", "switch off", "disable", "stop", "remove", "shut off", "deactivate", "drop",
        "виключити", "вимкнути", "не показуй", "прибрати", "заблокуй",
        "вимкнеш", "виключиш", "відключиш", "прибери мені", "не відображай", "погаси", "погасити",
        "погасиш", "вигаси", "гаси", "погаси вже", "погаси мені",
        "залиши вимкненим", "щоб не працювало", "хай не працює", "вимкни вже",
        "turn back off", "leave disabled", "hide", "выключишь", "оставь выключенным",
    ],
    "down": [
        "зменш", "приглуши", "зменшити", "послаб", "приглушити", "скрути", "понизь", "трохи зменш",
        "уменьши", "уменьшить", "понизить", "приглушить", "ослабь", "понизь", "сбавь", "сделай слабее",
        "turn down", "decrease", "reduce", "lower", "dim", "dial down", "decrease the", "tone down",
        "поменше", "зроби тихіше", "зроби слабше", "зроби менш яскравими", "хочу слабше",
        "зменши", "стиши", "зменш трохи", "ледь приглуши", "хай будуть тихіші", "скрути трошки",
        "make slightly lower", "soften", "послабее", "приглуши немного",
    ],
    "up": [
        "збільши", "збільш", "підсиль", "посиль", "додай більше", "підніми", "підкрути", "збільшити",
        "увеличь", "увеличить", "прибавь", "усиль", "подними", "повысь", "усилить", "сделай сильнее",
        "turn up", "increase", "raise", "boost", "brighten", "dial up", "intensify",
        "побільше", "зроби сильніше", "зроби яскравіше", "додай сили", "підкрути сильніше",
        "підсиль трохи", "ще гучніше", "зроби більш яскравими", "хай будуть густіші",
        "make slightly brighter", "make louder", "чуть ярче", "добавь немного",
    ],
    "greeting": [
        "привіт", "привітик", "добрий день", "вітаю", "здоров", "здоровенькі були",
        "привет", "приветик", "здравствуйте", "добрый день", "доброе утро", "здравствуй",
        "hi", "hello", "hey", "hi there", "good morning", "good evening",
    ],
    "help": [
        "допоможи", "що ти вмієш", "шо ти вмієш", "що можна тут робити", "як ти працюєш", "покажи команди",
        "помоги", "что ты умеешь", "что здесь можно делать", "как ты работаешь", "покажи команды",
        "help", "help me", "what can you do", "how do you work", "what commands can I use", "show commands",
    ],
    "unknown": [
        "я думаю", "до речі", "як налаштувати", "чому", "не вимикай", "чи можна", "будь ласка",
        "как настроить", "почему", "не отключай", "мне нравится", "нужен ли", "это", "посоветуй",
        "how to", "how can I", "don't turn", "what if", "why", "should I", "do you know", "can you",
        "open", "show", "find", "search", "знайди", "відкрий", "покажи", "найди", "открой",
        "зміни", "постав", "измени", "change", "set", "weather", "погода", "я хочу",
        "як мені", "чи можливо", "не треба нічого", "тільки покажи", "як виглядає",
        "що станеться", "які налаштування", "чи увімкнено", "чому вимкнено", "де ввімкнути",
        "не вмикай", "не змінюй", "лиш як було", "чому так", "мені подобається", "скажи чи",
        "is it on", "is it turned off", "don't disable", "leave as it is", "какой вариант", "не меняй",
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
