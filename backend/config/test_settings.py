import os
import runpy
from pathlib import Path
from unittest.mock import patch

from django.test import SimpleTestCase


def deployment_settings(**environment):
    # Exercise startup defaults independently of the developer's .env file.
    with (patch.dict(os.environ, environment, clear=True),
          patch.object(Path, "exists", return_value=False)):
        return runpy.run_path(str(Path(__file__).with_name("settings.py")))


class DeploymentSettingsTests(SimpleTestCase):
    def test_production_rejects_default_and_example_keys(self):
        for environment in ({}, {"DJANGO_SECRET_KEY": ""}, {"DJANGO_SECRET_KEY": "change-me"}):
            with (self.subTest(environment=environment),
                  self.assertRaisesRegex(RuntimeError, "DJANGO_SECRET_KEY")):
                deployment_settings(DJANGO_DEBUG="0", **environment)

    def test_direct_and_proxied_rate_limits(self):
        direct = deployment_settings()
        vercel = deployment_settings(VERCEL="1", DJANGO_SECRET_KEY="test-only")
        proxied = deployment_settings(THROTTLE_NUM_PROXIES="2")
        self.assertEqual(direct["REST_FRAMEWORK"]["NUM_PROXIES"], 0)
        self.assertEqual(vercel["REST_FRAMEWORK"]["NUM_PROXIES"], 1)
        self.assertEqual(proxied["REST_FRAMEWORK"]["NUM_PROXIES"], 2)
        with self.assertRaisesRegex(RuntimeError, "THROTTLE_NUM_PROXIES"):
            deployment_settings(THROTTLE_NUM_PROXIES="-1")
