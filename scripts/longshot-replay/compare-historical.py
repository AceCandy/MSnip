#!/usr/bin/env python3
"""将 baseline.txt 与 Replay --report 的 JSON 或 --compare 的控制台记录按用例逐项对照。

用法：python3 compare-historical.py baseline.txt replay.json > comparison.tsv
汇总写入 stderr。退出 1 表示当前有红例、相对历史降档或缺少比较用的 golden，2 表示记录无效。
"""
import argparse
import csv
import json
import re
import sys
from collections import Counter
from pathlib import Path


GREEN, YELLOW, RED = '✅', '🟡', '❌'
RANK = {RED: 0, YELLOW: 1, GREEN: 2}
COLUMNS = ('key', 'historical', 'legacyVerdict', 'primary', 'change', 'bad', 'strict',
           'coherent', 'narrow', 'mosaic', 'rulerWrong', 'rulerMissing', 'golden', 'detail')


def add(rows, key, row):
    if not isinstance(key, str) or not re.fullmatch(r'[^/\t\r\n]+/(gentle|fast|updown)/(full|short)', key):
        raise ValueError(f'无效用例名 {key!r}')
    if key in rows or row['primary'] not in RANK:
        raise ValueError(f'用例重复或判定无效 {key}')
    rows[key] = row


def historical(text):
    rows = {}
    for line in text.splitlines():
        if line[:1] in RANK:
            mark, body = line.split(' ', 1)
            fields = body.split('\t')
            add(rows, '/'.join(fields[:3]), {'primary': mark})
    return rows


def json_report(text):
    rows = {}
    for case in json.loads(text):
        p, ruler, geometry = (case.get(k, {}) for k in ('pixels', 'ruler', 'geometry'))
        detail = [geometry.get('status'), geometry.get('firstViolation'), *case['reasons']]
        add(rows, case['key'], dict(primary=case['verdict'], legacyVerdict=case.get('legacyVerdict'),
            bad=p.get('bad'), strict=p.get('strictRowCheck'), coherent=p.get('coherent'),
            narrow=p.get('narrow'), mosaic=p.get('mosaic'), rulerWrong=ruler.get('wrong'),
            rulerMissing=ruler.get('unreadable'), golden=case.get('golden', {}).get('status'),
            detail=' | '.join(d for d in detail if d)))
    return rows


def console_report(text):
    rows = {}
    for line in text.splitlines():
        if line[:1] not in RANK:
            continue
        mark, body = line.split(' ', 1)
        key, *fields = body.split('\t')
        row = {'primary': mark, 'detail': ' | '.join(fields)}
        for field in fields:
            if field.startswith('原门槛 '):
                row['legacyVerdict'] = field.split()[1]
            elif field.startswith('错行 '):
                row['bad'] = int(field.split()[1])
            elif field.startswith('严格列 '):
                m = re.fullmatch(r'严格列 (\S+) 原帧整行 (\d+)/\d+ 各帧一致 \d+ 少数分区未匹配 (\d+) \[[^\]]*\] 跨帧拼行 (\d+) \[[^\]]*\]', field)
                if not m:
                    raise ValueError(f'{key} 严格列格式有变，请使用 --report 的 JSON')
                row.update(zip(('strict', 'coherent', 'narrow', 'mosaic'), m.groups()))
            elif field.startswith('刻度错 '):
                _, wrong, _, unreadable, *_ = field.split()
                row.update(rulerWrong=int(wrong), rulerMissing=int(unreadable))
            elif field == '与基准一致': row['golden'] = 'identical'
            elif field.startswith('基准尺寸 '): row['golden'] = 'size'
            elif field.startswith('基准像素差 '): row['golden'] = 'pixels'
            elif field == '无基准': row['golden'] = 'missing'
            elif field == '基准无法解码': row['golden'] = 'invalid'
        add(rows, key, row)
    footer = re.findall(r'^合计 (\d+) 例，✅ (\d+)，🟡 (\d+)，❌ (\d+)\s*$', text, re.MULTILINE)
    counts = Counter(row['primary'] for row in rows.values())
    if len(footer) != 1 or tuple(map(int, footer[0])) != (len(rows), counts[GREEN], counts[YELLOW], counts[RED]):
        raise ValueError('控制台记录不完整或合计与逐例不符')
    return rows


def compare(old, current, expected):
    if len(old) != expected or old.keys() != current.keys():
        missing = sorted(old.keys() - current.keys())
        extra = sorted(current.keys() - old.keys())
        raise ValueError(f'应为 {expected} 例，historical {len(old)}，当前 {len(current)}，缺 {missing}，多 {extra}')
    transitions = Counter()
    missing_golden = 0
    for key in sorted(current):
        row = current[key]
        prior, primary, legacy = old[key]['primary'], row['primary'], row.get('legacyVerdict')
        if (primary != RED or row.get('strict')) and legacy not in RANK:
            raise ValueError(f'{key} 缺少同一输出的原门槛判定')
        if legacy in RANK and RANK[primary] > RANK[legacy]:
            raise ValueError(f'{key} 主判定放宽了同一输出的原门槛 {legacy} → {primary}')
        transitions[prior, primary] += 1
        missing_golden += row.get('golden') not in ('identical', 'size', 'pixels')
        change = '升档' if RANK[primary] > RANK[prior] else '降档' if RANK[primary] < RANK[prior] else '持平'
        row.update(key=key, historical=prior, change=change)
    out = csv.DictWriter(sys.stdout, fieldnames=COLUMNS, delimiter='\t', lineterminator='\n')
    out.writeheader()
    out.writerows(current[k] for k in sorted(current))
    for label, marks in [('historical', [r['primary'] for r in old.values()]),
                         ('同输出原门槛', [r.get('legacyVerdict') for r in current.values()]),
                         ('主判定', [r['primary'] for r in current.values()])]:
        counts = Counter(marks)
        print(label, *(f'{v} {counts[v]}' for v in (GREEN, YELLOW, RED)), f'未判 {counts[None]}', file=sys.stderr)
    print('historical → 主判定', *(f'{a}→{b} {n}' for (a, b), n in sorted(transitions.items())), file=sys.stderr)
    print(f'缺失或未比 golden {missing_golden}', file=sys.stderr)
    return int(bool(missing_golden or any(b == RED or RANK[b] < RANK[a] for a, b in transitions)))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('historical', type=Path)
    parser.add_argument('report', type=Path)
    parser.add_argument('--expect-cases', type=int, default=126)
    args = parser.parse_args()
    try:
        if args.expect_cases <= 0:
            raise ValueError('用例数必须大于零')
        old = historical(args.historical.read_text(encoding='utf-8'))
        text = args.report.read_text(encoding='utf-8')
        current = json_report(text) if text.lstrip().startswith('[') else console_report(text)
        return compare(old, current, args.expect_cases)
    except (OSError, ValueError, TypeError, KeyError, AttributeError, IndexError) as error:
        parser.exit(2, f'比较失败：{error}\n')


if __name__ == '__main__':
    sys.exit(main())
