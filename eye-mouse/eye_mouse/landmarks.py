"""MediaPipe Face Mesh 关键点索引 + 视线特征提取。

坐标约定：MediaPipe 返回的 x/y 是归一化坐标（x 按画面宽度归一化，y 按高度归一化）。
混合 x/y 计算距离时必须先乘 aspect = 宽/高 统一到同一尺度。
"""
from __future__ import annotations

import math

# 画面左侧那只眼（受试者的右眼）
R_EYE_OUTER, R_EYE_INNER, R_EYE_UP, R_EYE_LOW = 33, 133, 159, 145
R_IRIS_PTS = (468, 469, 470, 471, 472)
# 画面右侧那只眼（受试者的左眼）
L_EYE_INNER, L_EYE_OUTER, L_EYE_UP, L_EYE_LOW = 362, 263, 386, 374
L_IRIS_PTS = (473, 474, 475, 476, 477)
NOSE_TIP = 1
CHEEK_L, CHEEK_R = 234, 454

MIN_LANDMARKS = 478


def _pt(landmarks, i):
    lm = landmarks[i]
    return float(lm.x), float(lm.y)


def _iris_center(landmarks, indices):
    """取虹膜中心 + 环上 4 点的平均，比单个中心点更抗抖动。"""
    xs = [float(landmarks[i].x) for i in indices]
    ys = [float(landmarks[i].y) for i in indices]
    return sum(xs) / len(xs), sum(ys) / len(ys)


def eye_coords(corner_a, corner_b, iris, aspect):
    """以「眼角连线」为横轴的虹膜坐标（旋转/缩放不变）。

    along: 0 = 左眼角, 1 = 右眼角（按 x 排序后）
    perp : 虹膜到眼角连线的有符号垂直距离 / 眼宽，正值 = 在连线下方

    相比用上下眼睑做纵向归一化，眼角位置稳定得多（眼睑会跟着视线动）。
    """
    c1, c2 = (corner_a, corner_b) if corner_a[0] <= corner_b[0] else (corner_b, corner_a)
    ax, ay = c1[0] * aspect, c1[1]
    bx, by = c2[0] * aspect, c2[1]
    ix, iy = iris[0] * aspect, iris[1]
    ex, ey = bx - ax, by - ay
    l2 = ex * ex + ey * ey
    if l2 < 1e-12:
        return 0.5, 0.0
    vx, vy = ix - ax, iy - ay
    along = (vx * ex + vy * ey) / l2
    perp = (ex * vy - ey * vx) / l2      # cross(e, v) / |e|²
    return along, perp


def _dist(a, b, aspect):
    return math.hypot((b[0] - a[0]) * aspect, b[1] - a[1])


def head_pose(matrix):
    """从 4x4 面部变换矩阵粗略解出 yaw / pitch / roll（度）。

    不需要严格的欧拉角语义，只要随头部姿态单调变化即可，回归会自己学权重。
    """
    if matrix is None:
        return 0.0, 0.0, 0.0
    try:
        m = matrix
        yaw = math.degrees(math.atan2(float(m[0][2]), float(m[2][2])))
        pitch = math.degrees(math.asin(max(-1.0, min(1.0, -float(m[1][2])))))
        roll = math.degrees(math.atan2(float(m[1][0]), float(m[0][0])))
    except (TypeError, IndexError, ValueError):
        return 0.0, 0.0, 0.0
    return yaw, pitch, roll


def extract(landmarks, matrix=None, blendshapes=None, aspect=16.0 / 9.0):
    """把一帧的 478 个关键点压成一组视线特征；没检测到脸时返回 None。"""
    if not landmarks or len(landmarks) < MIN_LANDMARKS:
        return None

    r_iris = _iris_center(landmarks, R_IRIS_PTS)
    l_iris = _iris_center(landmarks, L_IRIS_PTS)

    r_out, r_in = _pt(landmarks, R_EYE_OUTER), _pt(landmarks, R_EYE_INNER)
    r_up, r_low = _pt(landmarks, R_EYE_UP), _pt(landmarks, R_EYE_LOW)
    l_in, l_out = _pt(landmarks, L_EYE_INNER), _pt(landmarks, L_EYE_OUTER)
    l_up, l_low = _pt(landmarks, L_EYE_UP), _pt(landmarks, L_EYE_LOW)

    gx_r, gy_r = eye_coords(r_out, r_in, r_iris, aspect)
    gx_l, gy_l = eye_coords(l_out, l_in, l_iris, aspect)

    # 眼睛张开度 = 上下眼睑距离 / 眼宽，眨眼时明显变小
    r_open = _dist(r_up, r_low, aspect) / max(1e-6, _dist(r_out, r_in, aspect))
    l_open = _dist(l_up, l_low, aspect) / max(1e-6, _dist(l_in, l_out, aspect))

    blink_l = blink_r = 0.0
    if blendshapes:
        try:
            scores = {c.category_name: float(c.score) for c in blendshapes}
            blink_l = scores.get("eyeBlinkLeft", 0.0)
            blink_r = scores.get("eyeBlinkRight", 0.0)
        except AttributeError:
            pass

    yaw, pitch, roll = head_pose(matrix)

    nose = _pt(landmarks, NOSE_TIP)
    cheek_l = _pt(landmarks, CHEEK_L)
    cheek_r = _pt(landmarks, CHEEK_R)

    return {
        "gx": (gx_l + gx_r) / 2.0,
        "gy": (gy_l + gy_r) / 2.0,
        "gx_l": gx_l,
        "gx_r": gx_r,
        "gy_l": gy_l,
        "gy_r": gy_r,
        "yaw": yaw,
        "pitch": pitch,
        "roll": roll,
        "nose_x": nose[0],
        "nose_y": nose[1],
        "scale": _dist(cheek_l, cheek_r, aspect),
        "open_l": l_open,
        "open_r": r_open,
        "blink_l": blink_l,
        "blink_r": blink_r,
    }


def is_blink(feat, threshold=0.65):
    """判断这一帧是不是闭眼/眨眼（这种帧的虹膜点会跳，不能用来控制光标）。

    blendshape 分数超过阈值（默认 0.65，个人校准按真实眨眼峰值推导 0.60–0.80）算眨眼；
    阈值不能太低——向下看屏幕底部时 eyeBlink 分数会自然升到 0.45–0.55。
    """
    if feat is None:
        return True
    if feat["blink_l"] > threshold or feat["blink_r"] > threshold:
        return True
    # 没有 blendshape 或真正接近闭合时的兜底：用眼睛张开度绝对下限
    return feat["open_l"] < 0.09 or feat["open_r"] < 0.09
