"""Print aggregate OpenCode usage from the current workflow step's private database."""

import json
import os
from pathlib import Path
import sqlite3
import sys


def collect(database, report):
    fields = ("input", "output", "reasoning", "cache_read", "cache_write")
    totals = ", ".join(
        f"sum(coalesce(json_extract(data, '$.tokens.{field.replace('_', '.')}'), 0))"
        for field in fields
    )
    with sqlite3.connect(f"{database.resolve().as_uri()}?mode=ro", uri=True) as connection:
        rows = connection.execute(
            f"""SELECT json_extract(data, '$.providerID'), json_extract(data, '$.modelID'), {totals}
                FROM message WHERE json_extract(data, '$.role') = 'assistant'
                GROUP BY 1, 2"""
        ).fetchall()
        report["subagent_sessions"] = connection.execute(
            "SELECT count(*) FROM session WHERE parent_id IS NOT NULL"
        ).fetchone()[0]
    models = {}
    for provider, model, *tokens in rows:
        if provider and model and any(tokens):
            models[f"{provider}/{model}"] = dict(zip(fields, tokens))
    if models:
        report["usage_available"] = True
        report["tokens"] = {field: sum(model[field] for model in models.values()) for field in fields}
        report["models"] = models


def main():
    database, attempts_file = map(Path, sys.argv[1:])
    attempts = attempts_file.stat().st_size if attempts_file.is_file() else 0
    report = {"attempts": attempts, "retries": max(0, attempts - 1), "usage_available": False}
    if database.is_file():
        try:
            collect(database, report)
        except sqlite3.Error:
            pass
    data = json.dumps(report, sort_keys=True).replace("`", "\\u0060")
    print(f"OpenCode usage: {data}")
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with Path(summary).open("a", encoding="utf-8") as stream:
            stream.write(f"### OpenCode usage\n\n```json\n{data}\n```\n")


if __name__ == "__main__":
    main()
