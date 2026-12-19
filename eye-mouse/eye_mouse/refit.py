"""离线重拟合 / 诊断：用 last_calibration.json 里的原始样本试不同模型和参数。

不需要摄像头，也不需要用户重新校准：

    python -m eye_mouse.refit              # 打印排行榜（前 15 名）
    python -m eye_mouse.refit --apply      # 把当前最优模型写回 calib.json
    python -m eye_mouse.refit --set gaze_quad4 --lam 0.3 --apply
"""
from __future__ import annotations

import argparse
import json
import os

from . import model as M

SUPPORT = os.path.expanduser("~/Library/Application Support/EyeMouse")
RAW_PATH = os.path.join(SUPPORT, "last_calibration.json")
CALIB_PATH = os.path.join(SUPPORT, "calib.json")


def load_raw(path=None):
    with open(path or RAW_PATH, encoding="utf-8") as f:
        return json.load(f)


def load_samples(clean=True, raw=None):
    raw = raw if raw is not None else load_raw()
    samples = raw["samples"]
    groups = raw["groups"]
    points = raw["points"]
    if clean:
        keep = M.filter_outliers(samples, groups)
        samples = [samples[i] for i in keep]
        groups = [groups[i] for i in keep]
    targets = [points[g] for g in groups]
    return samples, targets, groups, points


def main(argv=None):
    ap = argparse.ArgumentParser(prog="python -m eye_mouse.refit")
    ap.add_argument("--raw", default=RAW_PATH)
    ap.add_argument("--apply", action="store_true", help="把选中的模型写入 calib.json")
    ap.add_argument("--set", dest="set_name", default=None, help="指定线性特征集")
    ap.add_argument("--lam", type=float, default=None, help="指定正则强度")
    ap.add_argument("--top", type=int, default=15)
    args = ap.parse_args(argv)

    raw = load_raw(args.raw)
    samples, targets, groups, points = load_samples(raw=raw)
    n_raw = len(raw["samples"])
    print("样本: %d (清洗后 %d)，校准点 %d 个，屏幕坐标范围 %s" % (
        n_raw, len(samples), len(points),
        "%.0fx%.0f" % (max(p[0] for p in points), max(p[1] for p in points))))

    if args.set_name:
        names = M.FEATURE_SETS[args.set_name]
        lam = args.lam if args.lam is not None else 1.0
        spec = {"kind": "linear", "set_name": args.set_name, "names": names,
                "lam": float(lam), "label": args.set_name}
        errs = M.GazeModel.leave_one_point_out(samples, targets, groups, names, lam)
        rows = [(sorted(errs.values())[len(errs) // 2], spec, errs)]
    else:
        rows = M.evaluate(samples, targets, groups)

    print("\n%-28s %8s %8s  %s" % ("model", "lam", "median", "per-point"))
    for score, spec, errs in rows[:args.top]:
        per = " ".join("%d:%.0f" % (k + 1, v) for k, v in sorted(errs.items()))
        print("%-28s %8.4g %7.1fpt  %s" % (spec["label"], spec["lam"], score, per))

    score, spec, errs = rows[0]
    print("\n最优: %s  lam=%.4g  留一中位误差=%.1f pt" % (spec["label"], spec["lam"], score))

    if args.apply:
        import shutil
        model = M.fit_spec(samples, targets, spec, groups)
        meta = raw.get("meta") or {}
        if meta.get("screen_w") and meta.get("screen_h"):
            sw, sh = float(meta["screen_w"]), float(meta["screen_h"])
        else:
            from . import cursor as C
            _, _, sw, sh = C.screen_bounds()
        personal = M.personalize(model, samples, targets, groups, sw, sh,
                                 meta.get("blink_peaks") or [])
        model.personal = personal
        model.quality = {
            "loo_median": round(score, 1),
            "samples": len(samples),
            "raw_samples": len(raw.get("samples") or samples),
            "points": len(points),
            "per_point": {str(k + 1): round(v, 1) for k, v in sorted(errs.items())},
        }
        for path in (CALIB_PATH, RAW_PATH):
            try:
                if os.path.exists(path):
                    shutil.copy2(path, path + ".bak")
            except Exception:
                pass
        model.save(CALIB_PATH)
        # 同时把训练残差打印出来，和留一误差对比
        res = [((model.predict(s)[0] - t[0]) ** 2 + (model.predict(s)[1] - t[1]) ** 2) ** 0.5
               for s, t in zip(samples, targets)]
        res.sort()
        print("训练残差中位: %.1f pt；已写入 %s" % (res[len(res) // 2], CALIB_PATH))
        if personal:
            print("个人参数: 噪声 σx=%.1f σy=%.1f pt | 平滑=%.2fHz 限速=%.0fpt/s "
                  "跟随τ=%.3fs 死区=%.1fpt 唤醒=%.1fpt 确认=%.3fs | 眨眼阈值=%.2f(n=%d)"
                  % (personal["sigma_x"], personal["sigma_y"],
                     personal["smooth_hz"], personal["max_speed"],
                     personal["follow_tau"], personal.get("deadzone", 0),
                     personal.get("wake_radius", 0), personal["confirm_time"],
                     personal["blink_threshold"], personal["blink_peaks_n"]))


if __name__ == "__main__":
    main()
