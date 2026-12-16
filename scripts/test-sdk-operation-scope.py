"""Exercise the Swift catalog's audience boundary as backend routes evolve."""
from pathlib import Path
import runpy
import unittest

generator = runpy.run_path(str(Path(__file__).with_name("generate-sdk-operations.py")))


def item(name, tags, security, status="200"):
    return {"get": {"operationId": name, "tags": tags, "summary": name,
                    "security": security, "responses": {status: {}}}}


class ScopeTests(unittest.TestCase):
    def test_music_requires_standalone_user_access(self):
        paths = {f"/api/v1/{name}": item(name, ["Authentication"], [])
                 for name in generator["PUBLIC"]}
        operation = item("generateMusic", ["Music"], [{"bearerAuth": []}, {"apiKeyAuth": []}])
        paths["/api/v1/music"] = {"post": operation["get"]}
        paths["/api/v1/music/models"] = item("listMusicModels", ["Music"], [{"bearerAuth": []}, {"apiKeyAuth": []}])
        paths["/api/v1/music/internal"] = item("manageMusic", ["Music"], [{"workerAuth": []}])

        output = generator["generate"]({"paths": paths})
        self.assertIn('static var generateMusic: Self { Self(.POST, "/music", access: .bearerOrKey) }', output)
        self.assertIn('static var listMusicModels: Self { Self(.GET, "/music/models", access: .bearerOrKey) }', output)
        self.assertNotIn("manageMusic", output)

    def test_insights_only_expose_owner_operations(self):
        paths = {f"/api/v1/{name}": item(name, ["Authentication"], [])
                 for name in generator["PUBLIC"]}
        owner = {"bearerAuth": []}
        key = {"apiKeyAuth": []}
        browser = {"browserSession": [], "csrfToken": []}
        paths.update({
            "/api/v1/me/activity": item("listActivity", ["Activity"], [owner, browser]),
            "/api/v1/me/shared": item("unsafeActivity", ["Activity"], [owner, key]),
            "/api/v1/me/insights": item("listInsights", ["Insights"], [owner, browser]),
            "/api/v1/me/public": item("publicInsight", ["Insights"], []),
            "/api/v1/me/optional": item("optionalInsight", ["Insights"], [owner, {}]),
            "/api/v1/me/api": item("apiInsight", ["Insights"], [owner, key]),
            "/api/v1/me/worker": item("workerInsight", ["Insights"], [{"workerAuth": []}]),
            "/api/v1/me/browser": item("browserInsight", ["Insights"], [browser]),
            "/api/v1/me/operator": item("operatorInsight", ["Insights", "Administration"], [owner]),
        })
        output = generator["generate"]({"paths": paths})
        self.assertIn('static var listInsights: Self { Self(.GET, "/me/insights", access: .bearer) }', output)
        self.assertIn('static var listActivity: Self { Self(.GET, "/me/activity", access: .bearer) }', output)
        self.assertNotIn("unsafeActivity", output)
        for name in ("publicInsight", "optionalInsight", "apiInsight", "workerInsight", "browserInsight", "operatorInsight"):
            self.assertNotIn(name, output)

    def test_only_standalone_user_credentials_are_eligible(self):
        paths = {f"/api/v1/{name}": item(name, ["Authentication"], [])
                 for name in generator["PUBLIC"]}
        human = [{"bearerAuth": []}]
        paths.update({
            "/api/v1/allowed": item("ownedResource", ["Computers"], human),
            "/api/v1/admin/allowed": item("adminPath", ["Computers"], human),
            "/api/v1/machines": item("mixedAdmin", ["Machine administration", "Computers"], human),
            "/api/v1/code-reviews/admin/repositories": item("codeReviewAdmin", ["Code review"], human),
            "/api/v1/oauth/operation-authorizations": item("oauthStartOperationAuthorization", ["OAuth"], human),
            "/api/v1/worker": item("workerPair", ["Computers"], [{"bearerAuth": [], "workerAuth": []}]),
            "/api/v1/browser": item("redirectOnly", ["Integrations"], human, "302"),
        })
        output = generator["generate"]({"paths": paths})
        self.assertIn("static var ownedResource:", output)
        for name in ("adminPath", "mixedAdmin", "codeReviewAdmin", "oauthStartOperationAuthorization", "workerPair", "redirectOnly"):
            self.assertNotIn(name, output)


if __name__ == "__main__":
    unittest.main()
