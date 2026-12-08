#!/usr/bin/env python3
"""Proximity 캡슐 움직임 분석 — 녹화(motion.mp4)에서 프레임마다 캡슐 가로 범위를 잰다.

영상은 화면 (504,20)pt부터 720x80pt를 2배율로 자른 것(1440x160px).
칩은 화면 y 42.5..73.5pt, 글리프는 약 51..65pt → 캡슐 윗띠 y≈45..48pt(영상 50..56px)는 캡슐 채움·윗 경계광만 있고 글자가 없다.
사용: analyze_motion.py <motion.mp4> <ax-base.txt> <session.log>
"""
import json, subprocess, sys, statistics

W, BAND_Y, BAND_H = 1440, 50, 6
video, axfile, logfile = sys.argv[1:4]

def frames_gray():
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", video, "-vf", f"crop={W}:{BAND_H}:0:{BAND_Y},format=gray",
                          "-f", "rawvideo", "-"], capture_output=True, check=True).stdout
    size = W * BAND_H
    for i in range(len(raw) // size):
        chunk = raw[i * size:(i + 1) * size]
        yield [sum(chunk[r * W + x] for r in range(BAND_H)) / BAND_H for x in range(W)]

def times():
    out = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "frame=pts_time",
                          "-of", "csv=p=0", video], capture_output=True, text=True, check=True).stdout
    return [float(t.strip(",")) for t in out.split() if t.strip(",").strip()]

def slots():
    rows = []
    for line in open(axfile, encoding="utf-8"):
        parts = line.split()
        x, w = float(parts[0]), float(parts[2])
        rows.append(((x - 504) * 2, (x + w - 504) * 2, parts[4]))
    return rows

profiles = list(frames_gray())
ts = times()
n = min(len(profiles), len(ts))
profiles, ts = profiles[:n], ts[:n]
# 기준선: 마지막 0.6초(커서가 툴바에서 멀리 이탈한 Idle) 프레임의 열별 중앙값
tail = profiles[-36:]
baseline = [statistics.median(p[x] for p in tail) for x in range(W)]

def capsule(profile, threshold=5.0):
    diff = [profile[x] - baseline[x] for x in range(W)]
    best, start = None, None
    for x in range(W + 1):
        on = x < W and diff[x] > threshold
        if on and start is None:
            start = x
        elif not on and start is not None:
            if best is None or x - start > best[1] - best[0]:
                best = (start, x)
            start = None
    if best is None or best[1] - best[0] < 30:  # 30px(15pt) 미만은 잡음
        return None
    return best

caps = [capsule(p) for p in profiles]
slot_rows = slots()

def nearest_slot(cx):
    return min(range(len(slot_rows)), key=lambda i: abs((slot_rows[i][0] + slot_rows[i][1]) / 2 - cx))

# 세그먼트 시각(벽시계) → 영상 시각: 첫 움직임(느린 가로지르기 시작)으로 맞춘다
segs = {}
record_start = None
for line in open(logfile, encoding="utf-8"):
    if "record start" in line:
        record_start = float(line.split()[-1])
    if " seg " in line:
        parts = line.split()
        segs[parts[2]] = float(parts[3])
centers = [((c[0] + c[1]) / 2 if c else None) for c in caps]
widths = [((c[1] - c[0]) if c else 0) for c in caps]

# 느린 가로지르기 시작 = 캡슐 중심이 처음으로 꾸준히 오른쪽으로 움직이기 시작한 프레임
offset = None
for i in range(1, n - 10):
    window = [centers[j] for j in range(i, i + 10)]
    if all(v is not None for v in window) and window[-1] - window[0] > 20:
        offset = ts[i] - (segs["slow-traverse"] - record_start)
        break
offset = offset or 0.0

def frame_range(a, b):
    ta, tb = segs[a] - record_start + offset, segs[b] - record_start + offset
    return [i for i in range(n) if ta <= ts[i] < tb]

def stats(name, idx):
    pts = [(i, centers[i]) for i in idx if centers[i] is not None]
    jumps = [abs(pts[k][1] - pts[k - 1][1]) / 2 for k in range(1, len(pts))]  # pt 단위
    reversals = 0
    direction = 0
    for k in range(1, len(pts)):
        d = pts[k][1] - pts[k - 1][1]
        if abs(d) < 4:  # 2pt 미만 정지·잡음
            continue
        s = 1 if d > 0 else -1
        if direction and s != direction:
            reversals += 1
        direction = s
    seq = []
    for _, c in pts:
        s = nearest_slot(c)
        if not seq or seq[-1] != s:
            seq.append(s)
    return {
        "segment": name, "frames": len(idx), "frames_with_capsule": len(pts),
        "max_center_jump_pt": round(max(jumps), 1) if jumps else None,
        "p95_center_jump_pt": round(sorted(jumps)[int(len(jumps) * 0.95)], 1) if jumps else None,
        "direction_reversals": reversals,
        "slot_sequence": [slot_rows[s][2] for s in seq],
    }

report = {"video_frames": n, "duration_s": round(ts[-1] - ts[0], 3) if ts else 0,
          "effective_fps": round((n - 1) / (ts[-1] - ts[0]), 1) if n > 1 else 0,
          "frame_interval_max_ms": round(max(ts[k] - ts[k - 1] for k in range(1, len(ts))) * 1000, 1),
          "segments": []}
order = ["slow-traverse", "fast-traverse", "quick-exit", "re-approach", "prehover-traverse", "zigzag", "exit", "end"]
for a, b in zip(order, order[1:]):
    if a in segs and b in segs:
        report["segments"].append(stats(a, frame_range(a, b)))

# 재접근: 캡슐 폭이 늘어나는 동안 단조인지(2pt 이상 줄어드는 프레임 수)
idx = frame_range("re-approach", "prehover-traverse")
w = [widths[i] for i in idx if widths[i] > 0]
peak = w.index(max(w)) if w else 0
shrinks = sum(1 for k in range(1, peak + 1) if w[k] < w[k - 1] - 4)
report["re_approach_width_pt"] = {"start": w[0] / 2 if w else None, "peak": max(w) / 2 if w else None,
                                  "frames_to_peak": peak, "shrinking_frames_before_peak": shrinks}
# 이탈 후 Idle로 돌아오기까지
idx = frame_range("exit", "end")
gone = next((k for k, i in enumerate(idx) if caps[i] is None), None)
report["exit_to_idle_ms"] = round((ts[idx[gone]] - ts[idx[0]]) * 1000) if gone is not None and idx else None
print(json.dumps(report, ensure_ascii=False, indent=1))
