"""视线 → 屏幕坐标的回归模型（岭回归 / 核回归 + 特征标准化 + 留一自动选择）。"""
from __future__ import annotations

import json
import math
import os

import numpy as np

# 每个特征的取值函数。名字是 calib.json 里保存的稳定标识，不要随便改。
FEATURE_FUNCS = {
    "gx": lambda f: f["gx"],
    "gy": lambda f: f["gy"],
    "gx_l": lambda f: f["gx_l"],
    "gx_r": lambda f: f["gx_r"],
    "gy_l": lambda f: f["gy_l"],
    "gy_r": lambda f: f["gy_r"],
    "yaw": lambda f: f["yaw"],
    "pitch": lambda f: f["pitch"],
    "roll": lambda f: f["roll"],
    "nose_x": lambda f: f["nose_x"],
    "nose_y": lambda f: f["nose_y"],
    "scale": lambda f: f["scale"],
    "gx_gy": lambda f: f["gx"] * f["gy"],
    "gx2": lambda f: f["gx"] * f["gx"],
    "gy2": lambda f: f["gy"] * f["gy"],
    "gx_scale": lambda f: f["gx"] * f["scale"],
    "gy_scale": lambda f: f["gy"] * f["scale"],
    "gx_yaw": lambda f: f["gx"] * f["yaw"],
    "gy_pitch": lambda f: f["gy"] * f["pitch"],
}

# 候选特征集：只用眼球坐标（经过眼宽归一化、旋转/缩放不变）。
# 不要再用 yaw / pitch / scale 等头部姿态特征：校准和实时使用时头的位置不可能完全一样，
# 姿态稍微变一点（1° 或 2% 距离）回归就会把预测推到屏幕外（实测可漂 300–400pt）。
FEATURE_SETS = {
    "gaze2": ["gx", "gy"],
    "gaze3": ["gx", "gy", "gx_gy"],
    "gaze_quad4": ["gx", "gy", "gx_gy", "gx2"],
    "gaze_quad5": ["gx", "gy", "gx_gy", "gx2", "gy2"],
    "eyes_quad8": ["gx", "gy", "gx_l", "gx_r", "gy_l", "gy_r", "gx_gy", "gx2", "gy2"],
}

DEFAULT_FEATURES = FEATURE_SETS["gaze_quad4"]

KERNEL_BASE = ["gx", "gy"]


def feature_vector(feat, names=DEFAULT_FEATURES):
    return np.array([FEATURE_FUNCS[n](feat) for n in names], dtype=np.float64)


def _kernel_matrix(a, b, kernel, gamma):
    d2 = ((a[:, None, :] - b[None, :, :]) ** 2).sum(axis=-1)
    if kernel == "rbf":
        return np.exp(-gamma * d2)
    if kernel == "tps":
        return 0.5 * d2 * np.log(d2 + 1e-12)
    raise ValueError("未知核: %s" % kernel)


def _clip_features(x, feat_min, feat_max, pad=0.35):
    if feat_min is None or feat_max is None:
        return x
    span = np.maximum(feat_max - feat_min, 1e-9)
    return np.clip(x, feat_min - pad * span, feat_max + pad * span)


class GazeModel:
    """线性岭回归：标准化后的特征 -> 屏幕坐标（pt）。"""

    kind = "linear"

    def __init__(self, weights, mean, std, target_mean, names=None, lam=1.0, feature_set="",
                 personal=None, feat_min=None, feat_max=None, quality=None):
        self.weights = np.asarray(weights, dtype=np.float64)
        self.mean = np.asarray(mean, dtype=np.float64)
        self.std = np.asarray(std, dtype=np.float64)
        self.target_mean = np.asarray(target_mean, dtype=np.float64)
        self.names = list(names) if names else list(DEFAULT_FEATURES)
        self.lam = float(lam)
        self.feature_set = feature_set
        self.personal = dict(personal) if personal else {}
        self.quality = dict(quality) if quality else {}
        # 校准时的原始特征范围；实时特征超出范围太多时限制外推，防止二次项爆炸
        self.feat_min = np.asarray(feat_min, dtype=np.float64) if feat_min is not None else None
        self.feat_max = np.asarray(feat_max, dtype=np.float64) if feat_max is not None else None

    # ---------- 拟合 / 预测 ----------

    @staticmethod
    def fit(feats, targets, names=DEFAULT_FEATURES, lam=1.0, feature_set=""):
        X = np.asarray([feature_vector(f, names) for f in feats], dtype=np.float64)
        Y = np.asarray(targets, dtype=np.float64)
        mean = X.mean(axis=0)
        std = X.std(axis=0)
        std[std < 1e-8] = 1.0
        Xs = (X - mean) / std
        ym = Y.mean(axis=0)
        reg = lam * np.eye(Xs.shape[1])
        weights = np.linalg.solve(Xs.T @ Xs + reg, Xs.T @ (Y - ym))
        return GazeModel(weights, mean, std, ym, names, lam, feature_set,
                         feat_min=X.min(axis=0), feat_max=X.max(axis=0))

    def predict(self, feat):
        x = feature_vector(feat, self.names)
        x = _clip_features(x, self.feat_min, self.feat_max)
        x = (x - self.mean) / self.std
        y = x @ self.weights + self.target_mean
        return float(y[0]), float(y[1])

    # ---------- 质量评估 ----------

    @staticmethod
    def leave_one_point_out(feats, targets, groups, names=DEFAULT_FEATURES, lam=1.0):
        """留一校准点交叉验证，返回每个校准点的中位误差（pt）。"""
        feats = list(feats)
        targets = np.asarray(targets, dtype=np.float64)
        groups = np.asarray(groups)
        errors = {}
        for g in sorted(set(groups.tolist())):
            test = groups == g
            train = ~test
            if train.sum() < 8:
                continue
            m = GazeModel.fit([feats[i] for i in np.flatnonzero(train)], targets[train], names, lam)
            preds = np.array([m.predict(feats[i]) for i in np.flatnonzero(test)])
            d = np.linalg.norm(preds - targets[test], axis=1)
            errors[int(g)] = float(np.median(d))
        return errors

    # ---------- 持久化 ----------

    def to_dict(self):
        return {
            "version": 3,
            "kind": "linear",
            "features": self.names,
            "feature_set": self.feature_set,
            "weights": self.weights.tolist(),
            "mean": self.mean.tolist(),
            "std": self.std.tolist(),
            "target_mean": self.target_mean.tolist(),
            "lam": self.lam,
            "personal": dict(self.personal),
            "quality": dict(self.quality),
            "feat_min": self.feat_min.tolist() if self.feat_min is not None else None,
            "feat_max": self.feat_max.tolist() if self.feat_max is not None else None,
        }

    @classmethod
    def from_dict(cls, d):
        if d.get("kind") == "kernel":
            return KernelGazeModel.from_dict(d)
        names = d.get("features") or list(DEFAULT_FEATURES)
        return cls(d["weights"], d["mean"], d["std"], d["target_mean"],
                   names=names, lam=d.get("lam", 1.0), feature_set=d.get("feature_set", ""),
                   personal=d.get("personal") or {},
                   feat_min=d.get("feat_min"), feat_max=d.get("feat_max"),
                   quality=d.get("quality") or {})

    def save(self, path):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            json.dump(self.to_dict(), f, ensure_ascii=False, indent=2)

    @classmethod
    def load(cls, path):
        with open(path, encoding="utf-8") as f:
            return cls.from_dict(json.load(f))


class KernelGazeModel:
    """核岭回归（RBF / 薄板样条）：适合 20 点校准的平滑二维映射。"""

    kind = "kernel"

    def __init__(self, centers, alpha, gamma, kernel, gaze_mean, gaze_std, target_mean,
                 base_names=None, lam=1.0, feature_set="", personal=None,
                 feat_min=None, feat_max=None, quality=None):
        self.centers = np.asarray(centers, dtype=np.float64)
        self.alpha = np.asarray(alpha, dtype=np.float64)
        self.gamma = float(gamma)
        self.kernel = kernel
        self.gaze_mean = np.asarray(gaze_mean, dtype=np.float64)
        self.gaze_std = np.asarray(gaze_std, dtype=np.float64)
        self.target_mean = np.asarray(target_mean, dtype=np.float64)
        self.names = list(base_names or KERNEL_BASE)
        self.lam = float(lam)
        self.feature_set = feature_set
        self.personal = dict(personal) if personal else {}
        self.quality = dict(quality) if quality else {}
        self.feat_min = np.asarray(feat_min, dtype=np.float64) if feat_min is not None else None
        self.feat_max = np.asarray(feat_max, dtype=np.float64) if feat_max is not None else None

    @staticmethod
    def fit(feats, targets, base_names=None, kernel="rbf", gamma=1.0, lam=0.01,
            feature_set=""):
        names = list(base_names or KERNEL_BASE)
        X = np.asarray([feature_vector(f, names) for f in feats], dtype=np.float64)
        Y = np.asarray(targets, dtype=np.float64)
        mean = X.mean(axis=0)
        std = X.std(axis=0)
        std[std < 1e-8] = 1.0
        Z = (X - mean) / std
        ym = Y.mean(axis=0)
        K = _kernel_matrix(Z, Z, kernel, gamma)
        A = K + lam * np.eye(K.shape[0])
        try:
            alpha = np.linalg.solve(A, Y - ym)
        except np.linalg.LinAlgError:
            alpha = np.linalg.lstsq(A, Y - ym, rcond=None)[0]
        return KernelGazeModel(Z, alpha, gamma, kernel, mean, std, ym, names, lam,
                               feature_set, feat_min=X.min(axis=0), feat_max=X.max(axis=0))

    def predict(self, feat):
        x = feature_vector(feat, self.names)
        x = _clip_features(x, self.feat_min, self.feat_max)
        z = (x - self.gaze_mean) / self.gaze_std
        k = _kernel_matrix(z[None, :], self.centers, self.kernel, self.gamma)[0]
        y = k @ self.alpha + self.target_mean
        return float(y[0]), float(y[1])

    @staticmethod
    def leave_one_point_out(feats, targets, groups, base_names=None, kernel="rbf",
                            gamma=1.0, lam=0.01):
        feats = list(feats)
        targets = np.asarray(targets, dtype=np.float64)
        groups = np.asarray(groups)
        errors = {}
        for g in sorted(set(groups.tolist())):
            test = groups == g
            train = ~test
            if train.sum() < 8:
                continue
            m = KernelGazeModel.fit([feats[i] for i in np.flatnonzero(train)], targets[train],
                                    base_names, kernel, gamma, lam)
            preds = np.array([m.predict(feats[i]) for i in np.flatnonzero(test)])
            d = np.linalg.norm(preds - targets[test], axis=1)
            errors[int(g)] = float(np.median(d))
        return errors

    def to_dict(self):
        return {
            "version": 3,
            "kind": "kernel",
            "kernel": self.kernel,
            "gamma": self.gamma,
            "features": self.names,
            "feature_set": self.feature_set,
            "centers": self.centers.tolist(),
            "alpha": self.alpha.tolist(),
            "gaze_mean": self.gaze_mean.tolist(),
            "gaze_std": self.gaze_std.tolist(),
            "target_mean": self.target_mean.tolist(),
            "lam": self.lam,
            "personal": dict(self.personal),
            "quality": dict(self.quality),
            "feat_min": self.feat_min.tolist() if self.feat_min is not None else None,
            "feat_max": self.feat_max.tolist() if self.feat_max is not None else None,
        }

    @classmethod
    def from_dict(cls, d):
        return cls(d["centers"], d["alpha"], d.get("gamma", 1.0), d.get("kernel", "rbf"),
                   d["gaze_mean"], d["gaze_std"], d["target_mean"],
                   base_names=d.get("features") or KERNEL_BASE,
                   lam=d.get("lam", 1.0), feature_set=d.get("feature_set", ""),
                   personal=d.get("personal") or {},
                   feat_min=d.get("feat_min"), feat_max=d.get("feat_max"),
                   quality=d.get("quality") or {})

    save = GazeModel.save
    load = GazeModel.load


# ---------- 样本清洗 ----------

def filter_outliers(samples, groups, keys=("gx", "gy", "yaw", "pitch"), k=4.0, min_keep=5):
    """按校准点分组，剔除走神、眨眼恢复和眼动过渡帧。

    分两步：
    1. 在 (gx, gy) 平面上找每个点最密集的样本簇（稳态注视），先去掉明显跑偏的帧；
    2. 再按各特征相对簇内中位数的偏离做常规离群剔除。
    """
    groups = list(groups)
    keep = []
    for g in sorted(set(groups)):
        idx = [i for i, gg in enumerate(groups) if gg == g]
        if not idx:
            continue
        X = np.array([[samples[i]["gx"], samples[i]["gy"]] for i in idx], dtype=np.float64)
        # 1) 找最密集邻域：过渡帧和后眨眼漂移通常与稳态簇相距很远，但数量不少，
        #    直接按整组中位数/标准差会受它们影响，所以先做簇选择。
        gx_tol, gy_tol = 0.012, 0.007
        dx = (X[:, 0][:, None] - X[:, 0][None, :]) / gx_tol
        dy = (X[:, 1][:, None] - X[:, 1][None, :]) / gy_tol
        D = np.sqrt(dx * dx + dy * dy)
        counts = (D <= 1.0).sum(axis=1)
        med_all = np.median(X, axis=0)
        centers = np.flatnonzero(counts == counts.max())
        seed = int(centers[np.argmin(np.linalg.norm(X[centers] - med_all, axis=1))])
        cluster = D[seed] <= 1.0
        if cluster.sum() < min_keep:
            cluster = np.zeros(len(idx), dtype=bool)
            cluster[np.argsort(D[seed])[:min_keep]] = True
        Xc = X[cluster]
        cmed = np.median(Xc, axis=0)
        cmad = np.median(np.abs(Xc - cmed), axis=0) * 1.4826
        tol = np.maximum(np.array([0.010, 0.006]), k * cmad)
        score_xy = (np.abs(X[:, 0] - cmed[0]) / tol[0] +
                    np.abs(X[:, 1] - cmed[1]) / tol[1])
        good = score_xy <= 2.0
        if good.sum() < min_keep:
            order = np.argsort(score_xy)[:min_keep]
            good = np.zeros(len(idx), dtype=bool)
            good[order] = True

        # 2) 常规逐特征离群剔除（在簇内样本上）
        arr = {key: np.array([samples[i][key] for i in idx], dtype=np.float64) for key in keys}
        zsum = np.zeros(len(idx), dtype=np.float64)
        for key, v in arr.items():
            med = np.median(v[good])
            mad = np.median(np.abs(v[good] - med)) * 1.4826
            sd = max(mad, float(np.std(v[good])) * 0.5, 1e-6)
            good &= np.abs(v - med) <= k * sd
            zsum += np.abs(v - med) / sd
        if good.sum() < min_keep:
            order = np.argsort(zsum)[:min_keep]
            good = np.zeros(len(idx), dtype=bool)
            good[order] = True
        keep.extend(idx[j] for j in range(len(idx)) if good[j])
    return sorted(keep)


# ---------- 模型选择 ----------

def _rbf_sigmas():
    return (0.35, 0.5, 0.7, 1.0, 1.4)


def _linear_specs(sets=None, lams=(0.1, 0.3, 1.0, 3.0, 10.0)):
    for sname, names in (sets or FEATURE_SETS).items():
        for lam in lams:
            yield {
                "kind": "linear",
                "set_name": sname,
                "names": list(names),
                "lam": float(lam),
                "label": sname,
            }


def _kernel_specs():
    # RBF：sigma 是标准化特征空间里的长度尺度
    for sigma in _rbf_sigmas():
        gamma = 1.0 / (2.0 * sigma * sigma)
        for lam in (0.003, 0.01, 0.03, 0.1, 0.3, 1.0):
            yield {
                "kind": "kernel", "kernel": "rbf", "base_names": list(KERNEL_BASE),
                "gamma": gamma, "lam": float(lam),
                "label": "rbf σ=%.2f" % sigma,
            }
    # 薄板样条
    for lam in (0.0001, 0.0003, 0.001, 0.003, 0.01, 0.03, 0.1):
        yield {
            "kind": "kernel", "kernel": "tps", "base_names": list(KERNEL_BASE),
            "gamma": 0.0, "lam": float(lam), "label": "tps",
        }


def compact_by_group(feats, targets, groups):
    """把每个校准点的所有帧压成一条中位数样本（给核模型用，避免几百个中心拖慢/过拟合）。"""
    feat_keys = [k for k in FEATURE_FUNCS if feats and k in feats[0]]
    out_f, out_t, out_g = [], [], []
    targets = np.asarray(targets, dtype=np.float64)
    for g in sorted(set(groups)):
        idx = [i for i, gg in enumerate(groups) if gg == g]
        med = {}
        for k in feat_keys:
            try:
                med[k] = float(np.median([feats[i][k] for i in idx]))
            except (TypeError, ValueError):
                pass
        out_f.append(med)
        out_t.append(np.median(targets[idx], axis=0).tolist())
        out_g.append(g)
    return out_f, out_t, out_g


def fit_spec(feats, targets, spec, groups=None):
    if spec["kind"] == "linear":
        return GazeModel.fit(feats, targets, spec["names"], spec["lam"], spec["set_name"])
    kf, kt = feats, targets
    if groups is not None:
        kf, kt, _ = compact_by_group(feats, targets, groups)
    return KernelGazeModel.fit(kf, kt, spec["base_names"], spec["kernel"],
                               spec["gamma"], spec["lam"], spec["label"])


def _errors_for_spec(feats, targets, groups, spec):
    if spec["kind"] == "linear":
        return GazeModel.leave_one_point_out(feats, targets, groups, spec["names"], spec["lam"])
    kf, kt, kg = compact_by_group(feats, targets, groups)
    return KernelGazeModel.leave_one_point_out(kf, kt, kg, spec["base_names"],
                                               spec["kernel"], spec["gamma"], spec["lam"])


def evaluate(feats, targets, groups, sets=None, lams=(0.1, 0.3, 1.0, 3.0, 10.0),
             kernels=True):
    """离线评估：返回按中位留一误差升序排列的 [(score, spec, errors)]。"""
    out = []
    for spec in _linear_specs(sets, lams):
        errs = _errors_for_spec(feats, targets, groups, spec)
        if errs:
            vals = sorted(errs.values())
            out.append((vals[len(vals) // 2], spec, errs))
    if kernels:
        for spec in _kernel_specs():
            errs = _errors_for_spec(feats, targets, groups, spec)
            if errs:
                vals = sorted(errs.values())
                out.append((vals[len(vals) // 2], spec, errs))
    out.sort(key=lambda t: t[0])
    return out


def fit_best(feats, targets, groups, sets=None, lams=(0.1, 0.3, 1.0, 3.0, 10.0),
             kernels=True):
    """挑留一中位误差最小的模型，返回 (model, errors, spec)。"""
    table = evaluate(feats, targets, groups, sets, lams, kernels)
    if not table:
        raise RuntimeError("校准样本不足，无法拟合")
    score, spec, errors = table[0]
    return fit_spec(feats, targets, spec, groups), errors, spec


# ---------- 按人自动定参 ----------

def _clamp(v, lo, hi):
    return max(lo, min(hi, float(v)))


def personalize(model, samples, targets, groups, screen_w, screen_h, blink_peaks=None):
    """根据校准样本的预测残差，算出这个人的噪声水平并推导个性化控制参数。

    sigma_x / sigma_y 是稳健标准差（MAD×1.4826，pt）。参数原则：
      - 噪声越大 → 平滑越强、跟随时间常数越大、死区越大；
      - 眨眼幅度因人而异 → 用校准期记录到的眨眼 blendshape 峰值中位数定阈值。
    """
    res_x, res_y = [], []
    for s, t in zip(samples, targets):
        px, py = model.predict(s)
        res_x.append(px - t[0])
        res_y.append(py - t[1])
    if not res_x:
        return {}
    sigma_x = max(float(np.median(np.abs(res_x))) * 1.4826, 4.0)
    sigma_y = max(float(np.median(np.abs(res_y))) * 1.4826, 4.0)
    sigma_avg = 0.5 * (sigma_x + sigma_y)

    smooth_hz = _clamp(2.2 * 25.0 / max(25.0, sigma_avg), 1.8, 2.7)
    follow_tau = _clamp(0.10 * sigma_avg / 25.0, 0.09, 0.17)
    max_speed = _clamp(2600.0 + 20.0 * (sigma_avg - 25.0), 2400.0, 3200.0)
    deadzone = _clamp(0.22 * sigma_avg, 4.5, 8.0)
    wake_radius = _clamp(max(deadzone * 2.2, 0.55 * sigma_avg), 12.0, 22.0)
    confirm_time = _clamp(0.12 * sigma_avg / 25.0, 0.10, 0.18)

    peaks = [float(p) for p in (blink_peaks or []) if p is not None and p > 0]
    if len(peaks) >= 2:
        # 取真实眨眼峰值中位数的约 0.85 倍：向下看屏幕底部时 blendshape 分数会自然升到
        # 0.45–0.55，旧公式把它算成 0.49 会把看 Dock 误判成眨眼。真正的眨眼仍需
        # 张开度骤降来兜底，阈值提高后不会漏掉真眨眼。
        blink_threshold = _clamp(float(np.median(peaks)) * 0.85, 0.60, 0.80)
    else:
        blink_threshold = 0.65

    return {
        "version": 5,
        "sigma_x": round(sigma_x, 1),
        "sigma_y": round(sigma_y, 1),
        "smooth_hz": round(smooth_hz, 3),
        "follow_tau": round(follow_tau, 4),
        "max_speed": round(max_speed, 1),
        "deadzone": round(deadzone, 2),
        "wake_radius": round(wake_radius, 2),
        "confirm_time": round(confirm_time, 3),
        "blink_threshold": round(blink_threshold, 3),
        "screen_w": round(float(screen_w), 1),
        "screen_h": round(float(screen_h), 1),
        "blink_peaks_n": len(peaks),
    }
