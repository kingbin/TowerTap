FROM debian:bookworm-slim AS detector

ARG COMSKIP_REF=0b0785b320dc15a3cf497a7ed6731a930debee94
RUN apt-get update && apt-get install -y --no-install-recommends \
    autoconf automake build-essential ca-certificates git libargtable2-dev \
    libavcodec-dev libavformat-dev libavutil-dev libswscale-dev libtool pkg-config \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /src
RUN git init && git fetch --depth 1 https://github.com/erikkaashoek/Comskip.git "${COMSKIP_REF}" \
    && git checkout --detach FETCH_HEAD \
    && ./autogen.sh && ./configure --disable-gui && make -j2 \
    && mkdir /output && install -m 0755 comskip /output/comskip \
    && git rev-parse HEAD > /output/comskip.commit

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends \
    ffmpeg libargtable2-0 python3 \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir /data && chown 10001:10001 /data
COPY --from=detector /output/ /usr/local/bin/
WORKDIR /app
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 TABLO_DATA=/data
USER 10001:10001
EXPOSE 8080
COPY service.py review.html comskip.ini ./
CMD ["python3", "service.py"]
