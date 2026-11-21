"""Photographic TAN cutouts from the Legacy Surveys Sky Viewer."""
from django.conf import settings

from config.http import ExternalServiceError, http_get
from config.images import open_image
from .base import ImageProvider, NoCoverageError, ProviderError
from .dr10_footprint import covers


class LegacyViewerProvider(ImageProvider):
    service = "legacy_viewer"

    def __init__(self, key, layer, name, description, wavelength, coverage, all_sky, credit):
        self.key = key
        self.layer = layer
        self.name = name
        self.description = description
        self.wavelength = wavelength
        self.coverage = coverage
        self.all_sky = all_sky
        self.credit = credit

    def supports(self, ra, dec, fov_deg=None):
        return self.all_sky or covers(ra, dec)

    def fetch_cutout(self, ra, dec, fov_deg, rotation_deg, width_px, height_px):
        params = {
            "layer": self.layer, "ra": ra, "dec": dec,
            "width": width_px, "height": height_px,
            "pixscale": fov_deg * 3600 / width_px,
            # Viewer rotate is clockwise. NightSky measures image up east of north.
            "rotate": -rotation_deg,
        }
        try:
            response = http_get(settings.LEGACY_CUTOUT_URL, params=params)
            if response.url.path.endswith("/static/blank.jpg"):
                raise NoCoverageError(f"{self.name} has no image at the target")
            with open_image(response.content) as image:
                if image.format != "JPEG" or image.size != (width_px, height_px):
                    raise ProviderError("Survey returned an unexpected cutout format or size")
                # The viewer returns a successful JPEG filled with grey (32) for
                # missing optical coverage. A field edge may have data off-target.
                x, y = width_px // 2, height_px // 2
                center = image.crop((x - 4, y - 4, x + 4, y + 4)).convert("RGB")
                if not self.all_sky and center.getextrema() in (
                    ((32, 32),) * 3, ((0, 0),) * 3,
                ):
                    raise NoCoverageError(f"{self.name} has no image at the target")
        except (ExternalServiceError, OSError) as exc:
            raise ProviderError(f"{self.name} cutout unavailable: {exc}") from exc
        return response.content


DR10 = LegacyViewerProvider(
    "desi_dr10", "ls-dr10-south", "DESI Legacy DR10",
    "Visible-light imaging from the Dark Energy Camera.", "optical", "DR10 footprint", False,
    "Legacy Surveys / D. Lang (Perimeter Institute)",
)
UNWISE = LegacyViewerProvider(
    "unwise", "unwise-neo7", "unWISE",
    "Seven-year coadds of WISE 3.4 and 4.6 micron observations in representative colour.",
    "mid-infrared", "all-sky", True,
    "unWISE / NASA/JPL-Caltech / D. Lang (Perimeter Institute)",
)
