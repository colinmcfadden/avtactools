# syntax=docker/dockerfile:1

ARG PYTHON_VERSION=3.11.9

FROM python:${PYTHON_VERSION}-slim

LABEL fly_launch_runtime="flask"

WORKDIR /code

# System libraries required by opencv (pulled in by ultralytics) at runtime.
RUN apt-get update \
    && apt-get install -y --no-install-recommends libgl1 libglib2.0-0 \
    && rm -rf /var/lib/apt/lists/*

# Install CPU-only torch first: the default PyPI wheel bundles multi-GB CUDA
# libraries that are useless on Fly's CPU machines and can break the build.
# Its own layer, ahead of requirements.txt, so changing any other dependency
# does not reinstall it — that reinstall is most of a slow deploy.
RUN pip3 install --no-cache-dir torch==2.10.0 torchvision==0.25.0 \
        --index-url https://download.pytorch.org/whl/cpu

# Geoid grids for the 3D terrain (terrain_tiles.py): about 420 MB, the CONUS set
# the LiDAR build image has too. geoid_grids.py says why, and why each download
# has a timeout and is tried again. Their own layers, ahead of requirements.txt,
# with pyproj alone at the version requirements.txt pins (a test holds the two
# together), so changing any other dependency does not download them again.
ARG PYPROJ_VERSION=3.7.2
RUN pip3 install --no-cache-dir pyproj==${PYPROJ_VERSION}
COPY geoid_grids.py geoid_grids.py
RUN python geoid_grids.py

# The grids are files pip did not install, so the rest of requirements.txt
# leaves them where they are; the check fails the build if it did not.
COPY requirements.txt requirements.txt
RUN pip3 install --no-cache-dir -r requirements.txt \
    && python geoid_grids.py --check

COPY . .

EXPOSE 8080

# One worker — SAM holds ~1 GB and the rate limiter, QR and route-share stores
# live in process memory — but several threads, so terrain tiles and point
# cloud files are served side by side rather than queueing behind each other
# or behind an analysis. SAM itself is serialised by a lock. The generous
# timeout is for CPU inference.
CMD ["gunicorn", "--bind", "0.0.0.0:8080", "--workers", "1", "--threads", "8", "--timeout", "180", "app:app"]
