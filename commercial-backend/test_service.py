import unittest

from service import AnalysisError, media_plan, parse_edl, recording_path


class MediaContractTests(unittest.TestCase):
    def test_recording_paths_are_completed_playback_resource_candidates(self):
        self.assertEqual(recording_path("/recordings/series/episodes/42"), "/recordings/series/episodes/42")
        for invalid in ("http://dvr/recordings/series/episodes/1", "/guide/channels/1",
                        "/recordings/series/episodes/1/watch", "/recordings/series/episodes/../1"):
            with self.subTest(invalid=invalid), self.assertRaises(AnalysisError):
                recording_path(invalid)

    def test_local_manifest_preserves_byte_ranges_and_rolls_up_resource_sizes(self):
        source = ("#EXTM3U\n#EXT-X-TARGETDURATION:1\n"
                  "#EXTINF:1,\n#EXT-X-BYTERANGE:188@0\npart.ts\n"
                  "#EXTINF:1,\n#EXT-X-BYTERANGE:188\npart.ts\n#EXT-X-ENDLIST\n")
        manifest, assets, seconds = media_plan(source, "http://192.168.42.10/media.m3u8", "192.168.42.10")
        self.assertEqual(seconds, 2)
        self.assertEqual(assets, {"http://192.168.42.10/part.ts": ("media-0.ts", 376)})
        self.assertIn("#EXT-X-BYTERANGE:188@188\nmedia-0.ts", manifest)

    def test_reject_live_and_external_media(self):
        for tail in ("part.ts", "//example.com/media.ts\n#EXT-X-ENDLIST"):
            with self.subTest(tail=tail), self.assertRaises(AnalysisError):
                media_plan("#EXTM3U\n#EXTINF:1,\n" + tail,
                           "http://192.168.42.10/media.m3u8", "192.168.42.10")

    def test_edl_is_bounded_and_has_stable_ids(self):
        self.assertEqual(parse_edl("10.5 30.0 3\n31 45 3\n", 40), [
            {"id": 1, "start_seconds": 10.5, "end_seconds": 30.0},
            {"id": 2, "start_seconds": 31.0, "end_seconds": 40.0},
        ])
        for invalid in ("nan 20 3", "12 10 3", "3 7 0", "10 20 3\n15 30 3"):
            with self.subTest(invalid=invalid), self.assertRaises(AnalysisError):
                parse_edl(invalid, 40)
