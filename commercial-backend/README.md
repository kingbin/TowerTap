# Tablo commercial review

This local experiment finds candidate commercial breaks in finished recordings. It saves JSON timestamps and review decisions in a Docker volume. The browser shows each break on the original recording’s timeline and lets you accept or reject it.

## Run on the same network as the Tablo

From this directory:

```sh
docker compose -p tablo-commercial up --build -d
```

Open [Commercial review](http://127.0.0.1:8785). Choose a recently finished recording or paste a Tablo recording path, then select **Find break times**. Wait for the analysis and compare the suggested marks with playback of the original recording. Set `TABLO_HOST` in a local `.env` file or in your shell to the DVR’s private IPv4 address.

The service accepts one recording at a time. This experimental configuration allows recordings up to two hours and 900 MiB. The review interface is accessible from the Docker host on loopback. The service gets its source video from the configured Tablo and has no mount for the Tablo drive.

## Pipeline and data

1. Validate that the selected path identifies a finished Tablo recording.
2. Ask the Tablo’s legacy playback endpoint for its HLS playlist, require `#EXT-X-ENDLIST`, and fetch its declared byte ranges. This Tablo serves several MPEG-TS resources through port 80, with roughly one-second HLS segments described as byte ranges.
3. Use FFmpeg to remux the completed HLS presentation in a private, temporary directory. Check the timeline against the HLS segment durations and recorded duration. The underlying video is unchanged by stream copy.
4. Run Comskip over the temporary video. Its candidate detector combines dark frames, station logos, resolution changes and aspect-ratio behavior. Record the upstream source revision and configuration hash with the result.
5. Validate the candidates as ordered, non-overlapping intervals and retain them as JSON. Accepted and rejected decisions are stored separately from the original candidates. Scratch media is removed when processing ends, with additional isolation from the in-memory Docker scratch mount.

The named `marks` volume stores the resulting JSON. Stop the service with `docker compose -p tablo-commercial down` to keep saved marks available next time.

## API

| Request | Result |
| --- | --- |
| `GET /health` | Service status |
| `GET /api/recordings` | Recently finished recording paths and basic metadata |
| `POST /api/jobs` | Start or retrieve analysis for `{"recording_path":"/recordings/series/episodes/123"}` |
| `GET /api/jobs` | Running and saved analyses |
| `GET /api/jobs/<id>` | Processing status or timestamp and review report |
| `POST /api/review` | Save `{"id":"…","candidate_id":1,"decision":"accepted"}` with decisions `accepted`, `rejected`, or `pending` |

Candidate timestamps use an inclusive start and exclusive end in seconds from the original HLS playback start, including any recording padding. Each analysis ID is derived from DVR address, path, duration, size, recorded time and detector configuration. Changing the detector or its configuration creates a separate analysis and preserves prior reviews. The result retains the recording identity and duration for comparison before any app applies marks. An HTTP error or unsupported playlist format ends analysis without a result. The job can then be retried.

## Evaluation and integration


- Review recordings from several stations and genres, including sports, news, and scripted programming. Manually identify real ad intervals and compare on the AVPlayer timeline. Keep a separate set of recordings for validation after configuration changes.
- Assess seconds of program content falsely marked, coverage of genuine ads, and start and end boundary error. Historical Tablo cutlists can be a rough comparison where present. Human review is the reference for accuracy.
- After measuring accuracy, expose the service to the app over an authenticated LAN connection and offer a manual skip control for accepted ranges. Keep regular scrubbing available and apply the same original playback timeline to resume positions. Introduce optional automatic seeking only after validation, with a quick way to return to the skipped segment.
- For a future permanently edited file, export separately to Mac or NAS storage and keep the original on the DVR. Tablo reports an external Seagate drive with its own recording layout and device database, and its documentation says non-native videos cannot be added to that drive through a supported workflow. Replacing a recording in place has additional integrity risks and is outside this experiment.

[Legacy API and HLS playback](https://github.com/jessedp/tablo-api-docs/blob/main/source/index.html.md) · [Comskip source](https://github.com/erikkaashoek/Comskip) · [FFmpeg HLS documentation](https://ffmpeg.org/ffmpeg-formats.html#hls) · [Tablo storage and exports](https://support.tablotv.com/hc/en-us/articles/201539847-Can-I-Save-Export-My-Tablo-s-Recorded-Videos-to-My-Devices-For-Offline-Viewing) · [Tablo storage compatibility](https://support.tablotv.com/hc/en-us/articles/360034872312-Can-I-Access-or-Add-Other-Non-Native-Video-Files-to-My-Tablo-s-Hard-Drive)
