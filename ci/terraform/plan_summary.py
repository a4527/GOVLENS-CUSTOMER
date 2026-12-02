#!/usr/bin/env python3
"""`terraform show -json` 출력에서 사람이 apply 승인 전에 볼 요약(Markdown)을 만든다.

GitHub run의 Summary 화면(`$GITHUB_STEP_SUMMARY`)에 쓰인다. 저장소가 공개일 수 있으므로
값은 참/거짓·숫자만 적는다(`block_public_acls: false → true`). 글자 값(버킷 이름, 정책 본문,
ARN)은 `값 생략`으로 둔다. 전체 값은 run artifact에서 본다.

사용법:
    python3 ci/terraform/plan_summary.py plan.full.json <plan_hash> <lineage> <serial>
"""

from __future__ import annotations

import json
import sys

_LABELS = {
    ("create",): "추가",
    ("update",): "변경",
    ("delete",): "삭제",
    ("delete", "create"): "교체",
    ("create", "delete"): "교체",
    ("read",): "읽기",
    ("no-op",): "변경 없음",
}


def _shown(value: object) -> str:
    """참/거짓·숫자만 그대로, 나머지는 생략한다(공개 저장소)."""
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return str(value)
    if value is None:
        return "없음"
    return "값 생략"


def attribute_lines(before: object, after: object, unknown: object) -> list[str]:
    """바뀌는(또는 새로 생기는) top-level 속성과 값. 계산 후 정해지는 값은 `(apply 후 결정)`."""
    before = before if isinstance(before, dict) else {}
    after = after if isinstance(after, dict) else {}
    unknown = unknown if isinstance(unknown, dict) else {}
    lines = []
    for key in sorted(set(before) | set(after)):
        old, new = before.get(key), after.get(key)
        if key in before and old == new:
            continue
        if unknown.get(key) is True:
            shown_new = "(apply 후 결정)"
        else:
            shown_new = _shown(new)
        if not before:
            if new is None and unknown.get(key) is not True:
                continue
            if shown_new == "값 생략":
                continue
            lines.append(f"`{key}`: {shown_new}")
        else:
            lines.append(f"`{key}`: {_shown(old)} → {shown_new}")
    return lines


def render(plan: dict, plan_hash: str, lineage: str, serial: str) -> str:
    rows = []
    counts = {"추가": 0, "변경": 0, "삭제": 0, "교체": 0}
    for change in plan.get("resource_changes") or []:
        actions = tuple((change.get("change") or {}).get("actions") or [])
        label = _LABELS.get(actions, "/".join(actions) or "?")
        if label in ("변경 없음", "읽기"):
            continue
        if label in counts:
            counts[label] += 1
        detail = ""
        if label in ("추가", "변경", "교체"):
            body = change.get("change") or {}
            detail = "<br>".join(
                attribute_lines(body.get("before"), body.get("after"), body.get("after_unknown"))
            )
        rows.append(f"| {label} | `{change.get('address', '?')}` | {detail} |")
    lines = [
        "## Terraform plan",
        "",
        f"**추가 {counts['추가']} · 변경 {counts['변경']} · 교체 {counts['교체']} · 삭제 {counts['삭제']}**",
        "",
    ]
    if rows:
        lines += ["| 동작 | 리소스 | 설정(참/거짓·숫자만, 글자 값 생략) |", "| --- | --- | --- |", *rows]
    else:
        lines.append("바뀌는 리소스가 없습니다.")
    if counts["삭제"] or counts["교체"]:
        lines += ["", "> ⚠️ 삭제·교체가 있습니다. Platform은 teardown이 아닌 조치에서 이를 수동 검토로 멈춥니다."]
    lines += [
        "",
        f"- plan_hash: `{plan_hash}` (apply는 이 값과 저장된 plan이 같을 때만 실행)",
        f"- state lineage/serial: `{lineage}` / `{serial}` (apply 직전 다시 대조)",
        "- 글자 값(이름·정책·ARN)은 공개 저장소라 생략했다. 전체 값은 이 run의 artifact `plan.full.json`.",
    ]
    return "\n".join(lines) + "\n"


def main() -> int:
    path, plan_hash, lineage, serial = sys.argv[1:5]
    with open(path, encoding="utf-8") as handle:
        plan = json.load(handle)
    sys.stdout.write(render(plan, plan_hash, lineage, serial))
    return 0


if __name__ == "__main__":
    sys.exit(main())
