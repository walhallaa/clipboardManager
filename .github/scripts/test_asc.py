import io
import json
import unittest
from unittest.mock import patch

import asc


def build(number):
    return {"attributes": {"version": number}}


class LatestBuildTests(unittest.TestCase):
    def setUp(self):
        self.token = patch.object(asc, "token", return_value="token").start()
        self.app_id = patch.object(asc, "app_id", return_value="app-id").start()
        self.get = patch.object(asc, "get").start()
        self.addCleanup(patch.stopall)

    def test_unscoped_lookup_keeps_previous_marketing_versions(self):
        self.get.return_value = {"data": [build("69"), build("1")]}
        self.assertEqual(asc.latest_build("com.example.app"), 69)
        query = self.get.call_args.kwargs
        self.assertEqual(query["filter[app]"], "app-id")
        self.assertNotIn("filter[preReleaseVersion.version]", query)

    def test_review_lookup_remains_version_scoped(self):
        self.get.return_value = {"data": [build("2"), build("1")]}
        self.assertEqual(asc.latest_build("com.example.app", "3.2.0"), 2)
        self.assertEqual(self.get.call_args.kwargs["filter[preReleaseVersion.version]"], "3.2.0")

    def test_maximum_can_be_on_later_page(self):
        next_page = f"{asc.API}/builds?cursor=abc%2Bdef%3D&limit=200"
        self.get.side_effect = [
            {"data": [build("1")], "links": {"next": next_page}},
            {"data": [build("69")], "links": {"next": None}},
        ]
        self.assertEqual(asc.latest_build("com.example.app"), 69)
        self.get.assert_called_with(next_page, "token")

    def test_no_builds(self):
        self.get.return_value = {"data": [], "links": {"next": None}}
        self.assertEqual(asc.latest_build("com.example.app"), 0)

    def test_no_app(self):
        self.app_id.return_value = None
        self.assertEqual(asc.latest_build("com.example.app"), 0)
        self.get.assert_not_called()

    def test_later_page_failure_does_not_return_partial_maximum(self):
        self.get.side_effect = [
            {"data": [build("1")], "links": {"next": f"{asc.API}/builds?cursor=next"}},
            OSError("request failed"),
        ]
        with self.assertRaisesRegex(OSError, "request failed"):
            asc.latest_build("com.example.app")

    def test_unscoped_lookup_refuses_to_ignore_dotted_build(self):
        self.get.return_value = {"data": [build("69"), build("100.1")]}
        with self.assertRaisesRegex(SystemExit, "non-integer build 100.1"):
            asc.latest_build("com.example.app")


class SetReleaseNotesTests(unittest.TestCase):
    def setUp(self):
        patch.object(asc, "token", return_value="token").start()
        patch.object(asc, "app_id", return_value="app-id").start()
        self.get = patch.object(asc, "get").start()
        self.patch = patch.object(asc, "patch").start()
        self.addCleanup(patch.stopall)
        self.notes = {"default": "Everything is faster.", "tr": "Her sey daha hizli.", "en-US": "Faster, US."}
        patch.object(asc.release_notes, "load", return_value=self.notes).start()

    def localizations(self, *locales):
        self.get.side_effect = [
            {"data": [{"id": "version-id"}]},
            {"data": [{"id": f"loc-{l}", "attributes": {"locale": l}} for l in locales]},
        ]

    def sent(self):
        return {call.args[0]: call.args[2]["data"]["attributes"]["whatsNew"] for call in self.patch.call_args_list}

    def test_exact_locale_then_language_then_default(self):
        self.localizations("en-US", "tr", "de-DE", "tr-TR")
        asc.set_release_notes("com.example.app", "3.2.0", "dir")
        self.assertEqual(self.sent(), {
            "appStoreVersionLocalizations/loc-en-US": "Faster, US.",
            "appStoreVersionLocalizations/loc-tr": "Her sey daha hizli.",
            "appStoreVersionLocalizations/loc-de-DE": "Everything is faster.",
            "appStoreVersionLocalizations/loc-tr-TR": "Her sey daha hizli.",
        })

    def test_missing_version_is_created(self):
        post = patch.object(asc, "post", return_value={"data": {"id": "new-id"}}).start()
        self.get.side_effect = [
            {"data": []},
            {"data": [{"id": "old", "attributes": {"versionString": "3.3.0", "appVersionState": "READY_FOR_DISTRIBUTION"}}]},
            {"data": [{"id": "loc-en-US", "attributes": {"locale": "en-US"}}]},
        ]
        asc.set_release_notes("com.example.app", "3.4.0", "dir")
        body = post.call_args.args[2]["data"]
        self.assertEqual(body["attributes"], {"platform": "MAC_OS", "versionString": "3.4.0"})
        self.assertEqual(self.get.call_args.args[0], "appStoreVersions/new-id/appStoreVersionLocalizations")
        self.assertEqual(self.sent(), {"appStoreVersionLocalizations/loc-en-US": "Faster, US."})

    def test_open_version_is_renamed_not_duplicated(self):
        post = patch.object(asc, "post").start()
        self.get.side_effect = [
            {"data": []},
            {"data": [{"id": "open", "attributes": {"versionString": "3.3.0", "appVersionState": "PREPARE_FOR_SUBMISSION"}}]},
            {"data": []},
        ]
        asc.set_release_notes("com.example.app", "3.4.0", "dir")
        post.assert_not_called()
        rename = self.patch.call_args_list[0]
        self.assertEqual(rename.args[0], "appStoreVersions/open")
        self.assertEqual(rename.args[2]["data"]["attributes"], {"versionString": "3.4.0"})


class WithdrawPendingTests(unittest.TestCase):
    def setUp(self):
        patch.object(asc, "token", return_value="token").start()
        patch.object(asc, "app_id", return_value="app-id").start()
        patch.object(asc.time, "sleep").start()
        self.get = patch.object(asc, "get").start()
        self.patch = patch.object(asc, "patch").start()
        self.addCleanup(patch.stopall)

    @staticmethod
    def submissions(*entries):
        return {
            "data": [
                {"id": sid, "attributes": {"state": state},
                 "relationships": {"appStoreVersionForReview": {"data": {"type": "appStoreVersions", "id": f"v-{sid}"}}}}
                for sid, state, _ in entries
            ],
            "included": [{"type": "appStoreVersions", "id": f"v-{sid}", "attributes": {"versionString": v}} for sid, _, v in entries],
        }

    def test_older_waiting_version_is_canceled_and_awaited(self):
        self.get.side_effect = [
            self.submissions(("s1", "WAITING_FOR_REVIEW", "3.4.0"), ("s0", "COMPLETE", "3.3.0")),
            {"data": {"attributes": {"state": "CANCELING"}}},
            {"data": {"attributes": {"state": "CANCELED"}}},
        ]
        asc.withdraw_pending("com.example.app", "3.4.1")
        self.assertEqual(self.patch.call_count, 1)
        self.assertEqual(self.patch.call_args.args[0], "reviewSubmissions/s1")
        self.assertEqual(self.patch.call_args.args[2]["data"]["attributes"], {"canceled": True})

    def test_same_version_and_finished_submissions_are_left_alone(self):
        self.get.side_effect = [self.submissions(("s1", "WAITING_FOR_REVIEW", "3.4.1"), ("s0", "COMPLETE", "3.3.0"))]
        asc.withdraw_pending("com.example.app", "3.4.1")
        self.patch.assert_not_called()


class LatestUploadTests(unittest.TestCase):
    def setUp(self):
        patch.object(asc, "token", return_value="token").start()
        self.app_id = patch.object(asc, "app_id", return_value="app-id").start()
        self.get = patch.object(asc, "get").start()
        self.addCleanup(patch.stopall)

    def test_returns_version_and_build_of_newest_upload(self):
        self.get.return_value = {
            "data": [{"attributes": {"version": "70"}}],
            "included": [{"attributes": {"version": "3.2.0"}}],
        }
        self.assertEqual(asc.latest_upload("com.example.app"), "3.2.0 70")
        query = self.get.call_args.kwargs
        self.assertEqual(query["sort"], "-uploadedDate")
        self.assertEqual(query["limit"], "1")

    def test_no_builds(self):
        self.get.return_value = {"data": []}
        with self.assertRaisesRegex(SystemExit, "No builds"):
            asc.latest_upload("com.example.app")


class WaitProcessedTests(unittest.TestCase):
    def setUp(self):
        patch.object(asc, "token", return_value="token").start()
        patch.object(asc, "app_id", return_value="app-id").start()
        self.get = patch.object(asc, "get").start()
        self.sleep = patch.object(asc.time, "sleep").start()
        self.addCleanup(patch.stopall)

    @staticmethod
    def state(value):
        return {"data": [{"attributes": {"processingState": value, "version": "70"}}]}

    def test_returns_once_valid(self):
        self.get.side_effect = [self.state("PROCESSING"), self.state("PROCESSING"), self.state("VALID")]
        asc.wait_processed("com.example.app", "3.2.0", "70")
        self.assertEqual(self.get.call_count, 3)
        self.assertEqual(self.sleep.call_count, 2)
        query = self.get.call_args.kwargs
        self.assertEqual(query["filter[version]"], "70")
        self.assertEqual(query["filter[preReleaseVersion.version]"], "3.2.0")

    def test_build_not_listed_yet_keeps_waiting(self):
        self.get.side_effect = [{"data": []}, self.state("VALID")]
        asc.wait_processed("com.example.app", "3.2.0", "70")
        self.assertEqual(self.sleep.call_count, 1)

    def test_failed_processing_stops(self):
        self.get.return_value = self.state("INVALID")
        with self.assertRaisesRegex(SystemExit, "failed processing"):
            asc.wait_processed("com.example.app", "3.2.0", "70")
        self.sleep.assert_not_called()

    def test_gives_up_after_timeout(self):
        self.get.return_value = self.state("PROCESSING")
        with patch.object(asc.time, "time", side_effect=[0, 0, 61]):
            with self.assertRaisesRegex(SystemExit, "still PROCESSING after 1 minutes"):
                asc.wait_processed("com.example.app", "3.2.0", "70", "1")


class GetTests(unittest.TestCase):
    @patch.object(asc.urllib.request, "urlopen")
    def test_encoded_pagination_url_is_unchanged(self, urlopen):
        url = f"{asc.API}/builds?cursor=abc%2Bdef%3D&limit=200"
        urlopen.return_value = io.BytesIO(json.dumps({"data": []}).encode())
        self.assertEqual(asc.get(url, "token"), {"data": []})
        request = urlopen.call_args.args[0]
        self.assertEqual(request.full_url, url)
        self.assertEqual(request.get_header("Authorization"), "Bearer token")

    @patch.object(asc.urllib.request, "urlopen")
    def test_initial_query_is_encoded(self, urlopen):
        urlopen.return_value = io.BytesIO(b'{"data": []}')
        asc.get("builds", "token", **{"filter[app]": "app-id"})
        self.assertEqual(urlopen.call_args.args[0].full_url, f"{asc.API}/builds?filter%5Bapp%5D=app-id")

    @patch.object(asc.urllib.request, "urlopen")
    def test_pagination_cannot_leak_token_to_another_origin(self, urlopen):
        for url in ("https://example.com/builds", "http://api.appstoreconnect.apple.com/v1/builds"):
            with self.subTest(url=url), self.assertRaises(ValueError):
                asc.get(url, "token")
        urlopen.assert_not_called()


if __name__ == "__main__":
    unittest.main()
