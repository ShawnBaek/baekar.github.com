#!/usr/bin/env python3
"""Turns a drive of the KITTI raw data (synced and rectified) into a BaekAR dataset.

KITTI is licensed CC BY-NC-SA 3.0: use it to measure, do not ship or commit it.
Download, about 0.5 GB per drive:

  base=https://s3.eu-central-1.amazonaws.com/avg-kitti/raw_data
  curl -O $base/2011_09_26_calib.zip
  curl -O $base/2011_09_26_drive_0001/2011_09_26_drive_0001_sync.zip
  unzip '*.zip'
  tools/kitti/kitti_to_baekar.py 2011_09_26 2011_09_26_drive_0001_sync kitti1

For the motion sensors at 100 Hz, also unpack 2011_09_26_drive_0001_extract.zip
(only its oxts folder is needed) and name it as a fourth argument:

  unzip 2011_09_26_drive_0001_extract.zip '*/oxts/*'
  tools/kitti/kitti_to_baekar.py 2011_09_26 2011_09_26_drive_0001_sync kitti1 2011_09_26/2011_09_26_drive_0001_extract/oxts

With --right at the end it takes the right camera, 54 cm beside the left one:
another visit to the same street for `baekar-eval memory LEFT --return RIGHT`.

Then:

  baekar-eval odometry kitti1 --out report
"""
import datetime
import glob
import json
import math
import os
import shutil
import sys


def calibration(path):
    values = {}
    for line in open(path):
        key, _, text = line.partition(":")
        try:
            values[key] = [float(x) for x in text.split()]
        except ValueError:
            pass
    return values


def multiply(a, b):
    return [[sum(a[i][k] * b[k][j] for k in range(4)) for j in range(4)] for i in range(4)]


def transform(r, t):
    return [r[0:3] + [t[0]], r[3:6] + [t[1]], r[6:9] + [t[2]], [0, 0, 0, 1]]


def inverse(m):
    r = [[m[j][i] for j in range(3)] for i in range(3)]
    return [r[i] + [-sum(r[i][k] * m[k][3] for k in range(3))] for i in range(3)] + [[0, 0, 0, 1]]


def quaternion(m):
    """x, y, z, w (Shepperd's method)."""
    diagonal = [m[0][0], m[1][1], m[2][2]]
    trace = sum(diagonal)
    if trace > 0:
        s = 2 * math.sqrt(trace + 1)
        return (m[2][1] - m[1][2]) / s, (m[0][2] - m[2][0]) / s, (m[1][0] - m[0][1]) / s, s / 4
    i = diagonal.index(max(diagonal))
    j, k = (i + 1) % 3, (i + 2) % 3
    s = 2 * math.sqrt(1 + m[i][i] - m[j][j] - m[k][k])
    q = [0, 0, 0, (m[k][j] - m[j][k]) / s]
    q[i], q[j], q[k] = s / 4, (m[j][i] + m[i][j]) / s, (m[k][i] + m[i][k]) / s
    return tuple(q)


def world_from_imu(v, scale):
    lat, lon, alt, roll, pitch, yaw = v[:6]
    earth = 6378137.0
    t = [scale * math.radians(lon) * earth, scale * earth * math.log(math.tan(math.radians(90 + lat) / 2)), alt]
    cr, sr, cp, sp, cy, sy = (f(a) for a in (roll, pitch, yaw) for f in (math.cos, math.sin))
    return transform([cy * cp, cy * sp * sr - sy * cr, cy * sp * cr + sy * sr,
                      sy * cp, sy * sp * sr + cy * cr, sy * sp * cr - cy * sr, -sp, cp * sr, cp * cr], t)


def seconds_of_day(text):
    time = datetime.datetime.fromisoformat(text[:19])
    return time.hour * 3600 + time.minute * 60 + time.second + float("0" + text[19:])


def motion(oxts, camera_from_imu):
    """Gyroscope and accelerometer in the axes of a phone held like this camera."""
    rows = ["timestamp,gx,gy,gz,ax,ay,az"]
    times = open(f"{oxts}/timestamps.txt").read().splitlines()
    for path, time in zip(sorted(glob.glob(f"{oxts}/data/*.txt")), times):
        v = [float(x) for x in open(path).read().split()]
        turned = [[sum(camera_from_imu[i][k] * v[o + k] for k in range(3)) for i in range(3)] for o in (17, 11)]
        # Phone axes from camera axes: x = -y, y = -x, z = -z.
        rows.append(f"{seconds_of_day(time):.6f}," + ",".join(f"{x:.6f}" for c in turned for x in (-c[1], -c[0], -c[2])))
    return rows


def main(day, drive, out, oxts=None, right=False):
    imu, velodyne = calibration(f"{day}/calib_imu_to_velo.txt"), calibration(f"{day}/calib_velo_to_cam.txt")
    camera = calibration(f"{day}/calib_cam_to_cam.txt")
    camera_from_imu = multiply(transform(camera["R_rect_00"], [0, 0, 0]),
                               multiply(transform(velodyne["R"], velodyne["T"]), transform(imu["R"], imu["T"])))
    side, p = ("01" if right else "00"), camera["P_rect_01" if right else "P_rect_00"]
    # Both cameras share a world, which starts at the left one.
    left_from_imu = [row[:] for row in camera_from_imu]
    camera_from_imu[0][3] += p[3] / p[0]
    folder = f"{day}/{drive}"
    images = sorted(glob.glob(f"{folder}/image_{side}/data/*.png"))
    if not images:
        sys.exit(f"{folder}/image_{side}/data has no images")
    times = open(f"{folder}/image_{side}/timestamps.txt").read().splitlines()
    os.makedirs(f"{out}/rgb", exist_ok=True)
    rows, first, scale = ["timestamp,rgb,depth,tx,ty,tz,qx,qy,qz,qw"], None, None
    for i, image in enumerate(images):
        name = os.path.splitext(os.path.basename(image))[0]
        v = [float(x) for x in open(f"{folder}/oxts/data/{name}.txt").read().split()]
        scale = scale or math.cos(math.radians(v[0]))
        imu_pose = world_from_imu(v, scale)
        first = first or inverse(multiply(imu_pose, inverse(left_from_imu)))
        pose = multiply(first, multiply(imu_pose, inverse(camera_from_imu)))
        shutil.copy(image, f"{out}/rgb/{name}.png")
        values = (pose[0][3], pose[1][3], pose[2][3]) + quaternion(pose)
        rows.append(f"{seconds_of_day(times[i]):.6f},rgb/{name}.png,," + ",".join(f"{x:.9f}" for x in values))
    open(f"{out}/frames.csv", "w").write("\n".join(rows) + "\n")
    if oxts:
        open(f"{out}/imu.csv", "w").write("\n".join(motion(oxts, camera_from_imu)) + "\n")
    size = camera["S_rect_00"]
    json.dump({"format": "baekar-dataset", "version": 1, "device": "KITTI",
               "intrinsics": {"fx": p[0], "fy": p[5], "cx": p[2], "cy": p[6], "width": int(size[0]), "height": int(size[1])}},
              open(f"{out}/baekar_dataset.json", "w"))
    print(f"{out}: {len(images)} frames")


if __name__ == "__main__":
    arguments = [a for a in sys.argv[1:] if a != "--right"]
    if len(arguments) not in (3, 4):
        sys.exit(__doc__)
    main(*arguments, right="--right" in sys.argv)
