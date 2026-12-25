"""JSON with comments and trailing commas, as editors and Gemini CLI accept it."""
import json
import re

TOKEN = re.compile(r'"(?:\\.|[^"\\])*"|//[^\n]*|/\*.*?\*/|,(?=\s*[}\]])', re.S)


def loads(text):
    # Comments go first, so a comma before a comment still counts as trailing in the second pass.
    text = TOKEN.sub(lambda m: m[0] if m[0][0] in '",' else " ", text)
    return json.loads(TOKEN.sub(lambda m: m[0] if m[0][0] == '"' else "", text))
