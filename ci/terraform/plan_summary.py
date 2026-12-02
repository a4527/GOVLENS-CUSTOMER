#!/usr/bin/env python3
"""`terraform show -json` 출력에서 사람이 apply 승인 전에 볼 요약(Markdown)을 만든다.

GitHub run의 Summary 화면(`$GITHUB_STEP_SUMMARY`)에 쓰인다. 저장소가 공개일 수 있으므로
리소스 주소·동작·바뀌는 **속성 이름**만 적고 값(버킷 이름, 정책 본문 등)은 적지 않는다.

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


def changed_attributes(before: object, after: object) -> list[str]:
    if not isinstance(before, dict) or not isinstance(after, dict):
        return []
    keys = sorted(set(before) | set(after))
    return [key for key in keys if before.get(key) != after.get(key)]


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
        if label == "변경":
            names = changed_attributes(change["change"].get("before"), change["change"].get("after"))
            detail = ", ".join(f"`{name}`" for name in names)
        rows.append(f"| {label} | `{change.get('address', '?')}` | {detail} |")
    lines = [
        "## Terraform plan",
        "",
        f"**추가 {counts['추가']} · 변경 {counts['변경']} · 교체 {counts['교체']} · 삭제 {counts['삭제']}**",
        "",
    ]
    if rows:
        lines += ["| 동작 | 리소스 | 바뀌는 속성 |", "| --- | --- | --- |", *rows]
    else:
        lines.append("바뀌는 리소스가 없습니다.")
    if counts["삭제"] or counts["교체"]:
        lines += ["", "> ⚠️ 삭제·교체가 있습니다. Platform은 teardown이 아닌 조치에서 이를 수동 검토로 멈춥니다."]
    lines += [
        "",
        f"- plan_hash: `{plan_hash}` (apply는 이 값과 저장된 plan이 같을 때만 실행)",
        f"- state lineage/serial: `{lineage}` / `{serial}` (apply 직전 다시 대조)",
        "- 값은 공개 저장소라 생략했다. 전체 plan은 이 run의 artifact `plan.full.json`.",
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
