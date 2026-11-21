#!/usr/bin/env python3
"""Fills in Candy's App Store listing through the App Store Connect API.

Sets the version (manual release), store text, URLs, category, review notes, screenshots and
the build. It never submits for review: that stays a human decision in App Store Connect.

Env: ASC_KEY_P8, ASC_KEY_ID, ASC_ISSUER_ID, VERSION. Screenshots: shots/*.png (in name order).
"""
import glob
import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.request

import jwt

API = "https://api.appstoreconnect.apple.com"
BUNDLE_ID = "com.iwdie.candy"
VERSION = os.environ["VERSION"]
DISPLAY_TYPE = "APP_IPHONE_67"  # 6.7"/6.9" iPhone set (1290 x 2796)
EDITABLE = {"PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY"}

SUPPORT_URL = "https://candylabs.tech/candy/"
MARKETING_URL = "https://candylabs.tech/"
PRIVACY_URL = "https://candylabs.tech/candy/privacy.html"
CONTACT_EMAIL = "yoginaveen02@gmail.com"

SUBTITLE = "Talk to your coding agent"
PROMO = ("Speak a request, approve changes and see your app from your phone while OpenCode works on your "
         "computer. Now with Hinglish voice and hands-free calls.")
KEYWORDS = "coding agent,ai,voice,remote,developer,hinglish,code,dictation,programming,terminal,vibe coding"
DESCRIPTION = """Candy is a voice-first remote for OpenCode, the open-source coding agent running on your own computer.

Step away from your desk and keep building:
• Type or speak requests in English, Hindi or Hinglish
• Follow the agent's replies and steps live
• Approve or deny actions with one tap, or just say yes
• See your running app or your whole PC screen in about a second
• Call Candy: a hands-free voice conversation with your agent, with voice commands like "stop", "screenshot" and "what are you doing?"
• Works with Bluetooth headsets

Your code stays on your computer. Candy talks directly to your own OpenCode server over your Wi-Fi or a secure remote link. No accounts, no ads, no tracking.

Getting started
1. Install OpenCode on your computer.
2. Start it and scan the pairing QR code with Candy.
No computer handy? Tap "Try demo" to look around.

Candy is an independent app and is not made by the OpenCode team."""
REVIEW_NOTES = """Candy is a remote control for OpenCode, an open-source coding agent that runs on the user's own computer. Candy has no accounts.

To review without a computer: on the first screen tap "Try demo". The demo works fully offline with sample chats, a permission request (Allow / Reject), a screenshot card, dictation and the "Call Candy" voice mode.

Microphone and speech recognition are used only while dictating or during "Call Candy". The camera is used only to scan the pairing QR code. Optional Sarvam voice modes stream audio to Sarvam AI for Hindi/Hinglish transcription and speech."""


def token():
    now = int(time.time())
    return jwt.encode({"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 1100, "aud": "appstoreconnect-v1"},
                      os.environ["ASC_KEY_P8"], algorithm="ES256", headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"})


def api(method, path, body=None, ok_missing=False):
    url = path if path.startswith("http") else API + path
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(url, data=data, method=method,
                                     headers={"Authorization": "Bearer " + token(), "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            raw = response.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as error:
        detail = error.read().decode(errors="replace")
        if ok_missing and error.code == 404:
            return None
        print(f"::error::{method} {path} -> {error.code}: {detail[:3000]}")
        error.candy_detail = detail
        raise


def step(name, fn):
    """Runs one part of the listing; a failure is reported and the rest still runs."""
    print(f"\n== {name}")
    try:
        fn()
        return True
    except Exception as error:  # noqa: BLE001 - report and continue
        print(f"::warning::{name} failed: {error}")
        return False


def main():
    app = api("GET", f"/v1/apps?filter[bundleId]={BUNDLE_ID}")["data"][0]
    app_id = app["id"]
    print("App:", app["attributes"]["name"], app_id)

    # Version (manual release, so approval never publishes by itself).
    versions = api("GET", f"/v1/apps/{app_id}/appStoreVersions?filter[platform]=IOS&limit=20")["data"]
    editable = [v for v in versions if v["attributes"]["appStoreState"] in EDITABLE]
    if editable:
        version = editable[0]
        version = api("PATCH", f"/v1/appStoreVersions/{version['id']}", {"data": {
            "type": "appStoreVersions", "id": version["id"],
            "attributes": {"versionString": VERSION, "releaseType": "MANUAL"}}})["data"]
    else:
        version = api("POST", "/v1/appStoreVersions", {"data": {
            "type": "appStoreVersions",
            "attributes": {"platform": "IOS", "versionString": VERSION, "releaseType": "MANUAL"},
            "relationships": {"app": {"data": {"type": "apps", "id": app_id}}}}})["data"]
    version_id = version["id"]
    print("Version:", version["attributes"]["versionString"], version["attributes"]["appStoreState"], version_id)

    results = {}

    # Store text on the version.
    locs = api("GET", f"/v1/appStoreVersions/{version_id}/appStoreVersionLocalizations")["data"]
    loc = next((l for l in locs if l["attributes"]["locale"].startswith("en")), locs[0] if locs else None)
    if loc is None:
        loc = api("POST", "/v1/appStoreVersionLocalizations", {"data": {
            "type": "appStoreVersionLocalizations", "attributes": {"locale": "en-US"},
            "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": version_id}}}}})["data"]
    loc_id = loc["id"]
    print("Locale:", loc["attributes"]["locale"])

    def text():
        assert len(KEYWORDS) <= 100, len(KEYWORDS)
        assert len(PROMO) <= 170, len(PROMO)
        api("PATCH", f"/v1/appStoreVersionLocalizations/{loc_id}", {"data": {
            "type": "appStoreVersionLocalizations", "id": loc_id,
            "attributes": {"description": DESCRIPTION, "keywords": KEYWORDS, "promotionalText": PROMO,
                           "supportUrl": SUPPORT_URL, "marketingUrl": MARKETING_URL}}})
    results["Store text"] = step("Store text", text)

    # App info: category, subtitle, privacy policy.
    def app_info():
        infos = api("GET", f"/v1/apps/{app_id}/appInfos")["data"]
        live = {"READY_FOR_SALE", "READY_FOR_DISTRIBUTION"}
        info = next((i for i in infos if i["attributes"].get("state") not in live
                     and i["attributes"].get("appStoreState") not in live), infos[0])
        api("PATCH", f"/v1/appInfos/{info['id']}", {"data": {
            "type": "appInfos", "id": info["id"],
            "relationships": {"primaryCategory": {"data": {"type": "appCategories", "id": "DEVELOPER_TOOLS"}},
                              "secondaryCategory": {"data": {"type": "appCategories", "id": "PRODUCTIVITY"}}}}})
        info_locs = api("GET", f"/v1/appInfos/{info['id']}/appInfoLocalizations")["data"]
        info_loc = next((l for l in info_locs if l["attributes"]["locale"].startswith("en")), info_locs[0])
        api("PATCH", f"/v1/appInfoLocalizations/{info_loc['id']}", {"data": {
            "type": "appInfoLocalizations", "id": info_loc["id"],
            "attributes": {"subtitle": SUBTITLE, "privacyPolicyUrl": PRIVACY_URL}}})
        print("Name:", info_loc["attributes"].get("name"))
    results["Category, subtitle, privacy URL"] = step("Category, subtitle, privacy URL", app_info)

    # Review notes. Apple needs a contact name and phone to create these, which are added by hand
    # in App Store Connect; once they exist, the notes are kept up to date here.
    def review():
        detail = api("GET", f"/v1/appStoreVersions/{version_id}/appStoreReviewDetail", ok_missing=True)
        if not (detail and detail.get("data")):
            print("No review details yet: add the contact name, phone and email in App Store Connect.")
            print("Notes to paste:\n" + REVIEW_NOTES)
            return
        rid = detail["data"]["id"]
        api("PATCH", f"/v1/appStoreReviewDetails/{rid}", {"data": {
            "type": "appStoreReviewDetails", "id": rid,
            "attributes": {"notes": REVIEW_NOTES, "demoAccountRequired": False}}})
    results["Review notes"] = step("Review notes", review)

    # Screenshots: replace the 6.7"/6.9" set.
    def screenshots():
        files = sorted(glob.glob("shots/upload/*.png"))
        assert files, "no screenshots in shots/upload"
        sets = api("GET", f"/v1/appStoreVersionLocalizations/{loc_id}/appScreenshotSets")["data"]
        shot_set = next((s for s in sets if s["attributes"]["screenshotDisplayType"] == DISPLAY_TYPE), None)
        if shot_set is None:
            shot_set = api("POST", "/v1/appScreenshotSets", {"data": {
                "type": "appScreenshotSets", "attributes": {"screenshotDisplayType": DISPLAY_TYPE},
                "relationships": {"appStoreVersionLocalization": {"data": {
                    "type": "appStoreVersionLocalizations", "id": loc_id}}}}})["data"]
        set_id = shot_set["id"]
        for old in api("GET", f"/v1/appScreenshotSets/{set_id}/appScreenshots")["data"]:
            api("DELETE", f"/v1/appScreenshots/{old['id']}")
        for path in files:
            blob = open(path, "rb").read()
            shot = api("POST", "/v1/appScreenshots", {"data": {
                "type": "appScreenshots", "attributes": {"fileName": os.path.basename(path), "fileSize": len(blob)},
                "relationships": {"appScreenshotSet": {"data": {"type": "appScreenshotSets", "id": set_id}}}}})["data"]
            for op in shot["attributes"]["uploadOperations"]:
                chunk = blob[op["offset"]:op["offset"] + op["length"]]
                headers = {h["name"]: h["value"] for h in op.get("requestHeaders", [])}
                put = urllib.request.Request(op["url"], data=chunk, method=op["method"], headers=headers)
                urllib.request.urlopen(put, timeout=120).read()
            api("PATCH", f"/v1/appScreenshots/{shot['id']}", {"data": {
                "type": "appScreenshots", "id": shot["id"],
                "attributes": {"uploaded": True, "sourceFileChecksum": hashlib.md5(blob).hexdigest()}}})
            print("Uploaded", os.path.basename(path))
    results["Screenshots"] = step("Screenshots", screenshots)

    # Build: the newest processed build of this version.
    def build():
        builds = api("GET", f"/v1/builds?filter[app]={app_id}&filter[preReleaseVersion.version]={VERSION}"
                            f"&filter[processingState]=VALID&sort=-uploadedDate&limit=1")["data"]
        assert builds, f"no processed build for {VERSION} yet"
        b = builds[0]
        api("PATCH", f"/v1/appStoreVersions/{version_id}/relationships/build",
            {"data": {"type": "builds", "id": b["id"]}})
        print("Build:", b["attributes"]["version"])
    results["Build"] = step("Build", build)

    # Age rating: Candy has none of the listed content. Field types vary (levels or yes/no),
    # so a rejected field is retried with the other type.
    def age_rating():
        infos = api("GET", f"/v1/apps/{app_id}/appInfos")["data"]
        live = {"READY_FOR_SALE", "READY_FOR_DISTRIBUTION"}
        info = next((i for i in infos if i["attributes"].get("state") not in live), infos[0])
        rating = api("GET", f"/v1/appInfos/{info['id']}/ageRatingDeclaration")["data"]
        keep = {"ageRatingOverride", "ageRatingOverrideV2", "koreaAgeRatingOverride", "kidsAgeBand",
                "developerAgeRatingInfoUrl", "gracRatingClassificationNumber"}
        yes_no = {"advertising", "ageAssurance", "gambling", "healthOrWellnessTopics", "lootBox", "messagingAndChat",
                  "parentalControls", "socialMedia", "socialMediaAgeRestricted", "unrestrictedWebAccess",
                  "userGeneratedContent"}
        values = {k: (False if k in yes_no else "NONE") for k in rating["attributes"] if k not in keep}
        for _ in range(12):
            try:
                api("PATCH", f"/v1/ageRatingDeclarations/{rating['id']}", {"data": {
                    "type": "ageRatingDeclarations", "id": rating["id"], "attributes": values}})
                return
            except urllib.error.HTTPError as error:
                raise_again = True
                body = getattr(error, "candy_detail", "")
                for key in list(values):
                    if f"/data/attributes/{key}" in body:
                        values[key] = "NONE" if values[key] is False else False
                        raise_again = False
                if raise_again:
                    raise
        raise RuntimeError("age rating fields kept failing")
    results["Age rating"] = step("Age rating", age_rating)

    def content_rights():
        api("PATCH", f"/v1/apps/{app_id}", {"data": {"type": "apps", "id": app_id,
            "attributes": {"contentRightsDeclaration": "DOES_NOT_USE_THIRD_PARTY_CONTENT"}}})
    results["Content rights"] = step("Content rights", content_rights)

    # Price: free, set only if no price exists yet.
    def price():
        current = api("GET", f"/v1/appPriceSchedules/{app_id}/manualPrices?include=appPricePoint&limit=5", ok_missing=True)
        if current and current.get("data"):
            print("Price already set:", json.dumps(current.get("included", []))[:300])
            return
        points = api("GET", f"/v1/apps/{app_id}/appPricePoints?filter[territory]=USA&limit=200")["data"]
        free = next(p for p in points if float(p["attributes"]["customerPrice"]) == 0)
        api("POST", "/v1/appPriceSchedules", {
            "data": {"type": "appPriceSchedules", "relationships": {
                "app": {"data": {"type": "apps", "id": app_id}},
                "baseTerritory": {"data": {"type": "territories", "id": "USA"}},
                "manualPrices": {"data": [{"type": "appPrices", "id": "${free}"}]}}},
            "included": [{"type": "appPrices", "id": "${free}", "attributes": {"startDate": None},
                          "relationships": {"appPricePoint": {"data": {"type": "appPricePoints", "id": free["id"]}}}}]})
        print("Price set to free")
    results["Price (free)"] = step("Price (free)", price)

    # Availability: every territory except mainland China (CallKit apps aren't allowed there),
    # and new ones automatically. Only if not set yet.
    def availability():
        if api("GET", f"/v1/apps/{app_id}/appAvailabilityV2", ok_missing=True):
            print("Availability already set")
            return
        territories, url = [], "/v1/territories?limit=200"
        while url:
            page = api("GET", url)
            territories += [t["id"] for t in page["data"]]
            url = page.get("links", {}).get("next")
        included = [{"type": "territoryAvailabilities", "id": f"${{t{i}}}", "attributes": {"available": t != "CHN"},
                     "relationships": {"territory": {"data": {"type": "territories", "id": t}}}}
                    for i, t in enumerate(territories)]
        api("POST", "/v2/appAvailabilities", {
            "data": {"type": "appAvailabilities", "attributes": {"availableInNewTerritories": True},
                     "relationships": {"app": {"data": {"type": "apps", "id": app_id}},
                                       "territoryAvailabilities": {"data": [
                                           {"type": "territoryAvailabilities", "id": x["id"]} for x in included]}}},
            "included": included})
        print("Available in", len(territories), "territories")
    results["Availability"] = step("Availability", availability)

    # Read-only: what still needs doing.
    def inspect():
        sets = api("GET", f"/v1/appStoreVersionLocalizations/{loc_id}/appScreenshotSets")["data"]
        for shot_set in sets:
            for shot in api("GET", f"/v1/appScreenshotSets/{shot_set['id']}/appScreenshots")["data"]:
                a = shot["attributes"]
                asset = a.get("imageAsset") or {}
                url = (asset.get("templateUrl") or "").replace("{w}", "430").replace("{h}", "932").replace("{f}", "png")
                print("SHOT", shot_set["attributes"]["screenshotDisplayType"], a.get("fileName"),
                      (a.get("assetDeliveryState") or {}).get("state"), url)
        infos = api("GET", f"/v1/apps/{app_id}/appInfos")["data"]
        for info in infos:
            rating = api("GET", f"/v1/appInfos/{info['id']}/ageRatingDeclaration", ok_missing=True)
            print("AGE_RATING", info["id"], json.dumps((rating or {}).get("data", {}).get("attributes"), sort_keys=True))
        for path in (f"/v1/apps/{app_id}/appPriceSchedule", f"/v1/apps/{app_id}/appAvailabilityV2"):
            found = api("GET", path, ok_missing=True)
            print("INFO", path, json.dumps(found)[:600] if found else "none")
    step("Inspect", inspect)

    print("\nSummary")
    for name, done in results.items():
        print(f"  {'OK  ' if done else 'FAIL'} {name}")
    print("Not done by this script: App Privacy answers, review contact name/phone, Submit for Review.")
    if not all(results.values()):
        sys.exit(1)


if __name__ == "__main__":
    main()
