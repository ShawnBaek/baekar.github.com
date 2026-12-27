# Third-party components

BaekAR is licensed under Apache-2.0 (`LICENSE`). Every dependency, bundled source, dataset and model is listed here with its license. The policy is in [docs/roadmap.md](docs/roadmap.md#license-policy): only permissive licenses go into what BaekAR builds and ships.

## Swift engine, demo and Android library

None, apart from Apple and Android system frameworks. `assets/marker/baekar.png` is our own work.

## Assets

| Path | Notes |
|---|---|
| `assets/image/` | Marker photos from the 2012 project. Some show people; confirm consent before redistributing outside this repository. |

## Models

Not part of the repository or the library; whoever uses them downloads and converts them (`tools/models`).

| Model | License | Used for |
|---|---|---|
| [MediaPipe Hand Landmarker](https://ai.google.dev/edge/mediapipe/solutions/vision/hand_landmarker), Google | Apache-2.0, as its model card says | `HandTracker` |
| [XFeat](https://github.com/verlab/accelerated_features), VeRLab, UFMG | Apache-2.0 | Measuring only (`LearnedFeatureDetector`) |

## Measurements

Not part of the repository; downloaded by whoever repeats them.

| Dataset | License |
|---|---|
| [KITTI raw data](https://www.cvlibs.net/datasets/kitti/raw_data.php) (`tools/kitti`) | CC BY-NC-SA 3.0: for measuring only |
