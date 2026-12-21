"""Local Google GNM v4 model and compact viewer mesh. No networking."""
from pathlib import Path
import hashlib
import io
import json
import time

import numpy as np
from PIL import Image
from gnm.prediction.predictors import gmr, landmarks
from gnm.prediction.predictors.core import camera
from gnm.prediction.predictors.detectors import iterative_detector
from gnm.shape import gnm_numpy

class FitUnavailable(Exception):
    """An unsupported or uncertain input; don't silently replace the fitter."""

class LocalFitter:
    def __init__(self, weights: Path):
        manifest = json.loads((Path(__file__).resolve().parent / "checkpoints.json").read_text())
        if len(manifest) != 5:
            raise ValueError("Invalid checkpoint manifest")
        for entry in manifest:
            path = weights / entry["relative"]
            if not path.resolve().is_relative_to(weights.resolve()):
                raise ValueError("Checkpoint outside the model directory")
            if path.is_symlink() or path.stat().st_size != entry["size"]:
                raise ValueError("Checkpoint metadata mismatch")
            with path.open("rb") as f:
                if hashlib.file_digest(f, "sha256").hexdigest() != entry["sha256"]:
                    raise ValueError("Checkpoint digest mismatch")
        self.detector = iterative_detector.IterativeDetector(
            model=landmarks.LandmarkModel.from_custom_dir(weights / "glr", accelerator="cpu"))
        self.regressor = gmr.GMRModel.from_custom_dir(
            weights / "gmr", signature="inference_with_camera_to_image", accelerator="cpu")
        self.head = gnm_numpy.GNM.from_custom_file(weights / "shape" / "gnm_head.npz")
        self.faces = np.asarray(self.head.triangles, dtype="<u4")
        if self.faces.ndim != 2 or self.faces.shape[1] != 3 or len(self.faces) != 35324:
            raise ValueError("Unknown GNM topology")

    def fit(self, png: bytes) -> tuple[bytes, dict]:
        begin = time.monotonic()
        if not 8 < len(png) <= 5 * 1024 * 1024 or png[:8] != b"\x89PNG\r\n\x1a\n":
            raise FitUnavailable("Need the approved PNG")
        with Image.open(io.BytesIO(png)) as im:
            if im.format != "PNG" or min(im.size) < 100 or max(im.size) > 4096:
                raise FitUnavailable("Unsupported PNG dimensions")
            image = np.asarray(im.convert("RGB"), dtype=np.uint8)
        height, width = image.shape[:2]
        boxes = self.detector.predict_from_image(image)
        if len(boxes) != 1:
            raise FitUnavailable("Need exactly one detectable face")
        roi = self.regressor.roi_from_box(boxes[0])
        intrinsics = camera.PinholeIntrinsics.from_image_sizes([(width, height)])
        p = self.regressor.predict_from_rois([image], [roi], camera_to_image=intrinsics.crop([roi]))
        identity, expr = (np.asarray(x[0], dtype=np.float32) for x in (p.identity, p.expression))
        rotations = np.zeros_like(p.rotations[0]); translation = np.zeros_like(p.translation[0])
        def mesh(expression):
            xyz = np.asarray(self.head(identity=identity, expression=expression,
                            rotations=rotations, translation=translation), dtype=np.float32)
            if xyz.shape != (17821, 3) or not np.isfinite(xyz).all() or np.any(np.ptp(xyz, axis=0) <= 0):
                raise FitUnavailable("Invalid mesh coordinates")
            return xyz
        a, b = mesh(np.zeros_like(expr)), mesh(expr)
        extent = float(np.max(np.ptp(a, axis=0)))
        if not 0.05 < extent < 10 or int(self.faces.max()) >= len(a):
            raise FitUnavailable("Invalid mesh bounds")
        delta = float(np.max(np.linalg.norm(b - a, axis=1)))
        if not 1e-7 < delta < extent / 2:
            raise FitUnavailable("Invalid fitted expression")
        # Neutral GNM model coordinates are already upright with positive Y.
        # Camera extrinsic conversion is not applied to canonical unposed vertices.
        # Apply the same uniform viewport scale to both meshes.
        center = (a.min(axis=0) + a.max(axis=0)) / 2
        axis = np.float32(1.84 / extent)
        a, b = ((x - center) * axis for x in (a, b))
        def normals(x):
            faces = self.faces
            cross = np.cross(x[faces[:, 1]] - x[faces[:, 0]], x[faces[:, 2]] - x[faces[:, 0]])
            result = np.zeros_like(x)
            for k in range(3):
                np.add.at(result, faces[:, k], cross)
            lens = np.linalg.norm(result, axis=1, keepdims=True)
            return result / np.maximum(lens, 1e-10)
        h = np.array([0x314d4e47, len(a), len(self.faces)], dtype="<u4")
        result = h.tobytes() + b"".join(np.asarray(x, dtype="<f4").tobytes()
                    for x in (a, b, normals(a), normals(b))) + self.faces.tobytes()
        return result, {"model": "Google GNM v4", "vertices": len(a), "triangles": len(self.faces),
                "expression": len(expr), "fitSeconds": round(time.monotonic()-begin, 2)}
