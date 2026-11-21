"""Registered survey cutouts and the wide-field NASA panorama."""
from django.conf import settings

from .base import ImageProvider
from .legacy_viewer import DR10, UNWISE
from .nasa_starmap import NasaStarMapProvider

PROVIDERS: list[ImageProvider] = [
    DR10,
    UNWISE,
    NasaStarMapProvider(),
]

_BY_KEY = {p.key: p for p in PROVIDERS}


def get_provider(key: str | None) -> ImageProvider | None:
    # Older clients may still send this key; never request the unlicensed survey.
    if key == "skyview_mellinger":
        key = "nasa_starmap_2020"
    key = key or settings.DEFAULT_PROVIDER
    return _BY_KEY.get("desi_dr10" if key == "dss2_color" else key)


def all_providers() -> list[ImageProvider]:
    return list(PROVIDERS)


def detail_providers() -> list[ImageProvider]:
    return [p for p in PROVIDERS if p.supports_detail]


def fallback_candidates(ra: float, dec: float, fov_deg: float | None = None,
                        exclude: ImageProvider | None = None,
                        service_failed: bool = False) -> list[ImageProvider]:
    """All-sky providers that cover the position and field size, default first."""
    default = get_provider(None)
    ordered = ([default] if default else []) + [p for p in PROVIDERS if p is not default]
    candidates = [p for p in ordered
                  if p is not exclude and p.all_sky and p.supports(ra, dec, fov_deg)]
    if exclude is not None and service_failed:
        candidates.sort(key=lambda p: p.service == exclude.service)  # stable sort
    return candidates


def fallback_provider(ra: float, dec: float, fov_deg: float | None = None,
                      exclude: ImageProvider | None = None) -> ImageProvider | None:
    candidates = fallback_candidates(ra, dec, fov_deg, exclude)
    return candidates[0] if candidates else None
