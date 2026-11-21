from django.conf import settings
from django.http import HttpResponse
from rest_framework.decorators import api_view, throttle_classes
from rest_framework.response import Response
from rest_framework.throttling import AnonRateThrottle

from config.throttles import HeavyRateThrottle
from config.errors import ApiError, CATALOG_UNAVAILABLE

from .registry import all_providers
from .legacy_viewer import DR10
from landmarks.catalog import get_catalog
from .serializers import ProviderSerializer, SkyImageRequestSerializer
from .services import get_sky_image


@api_view(["GET"])
def providers(request):
    data = ProviderSerializer([p.metadata() for p in all_providers()], many=True).data
    try:
        outside = [star.id for star in get_catalog().landmarks
                   if star.kind == "star" and not DR10.supports(star.ra, star.dec)]
    except ApiError as exc:
        if exc.code != CATALOG_UNAVAILABLE:
            raise
        outside = []  # Sky cutouts can still check the footprint by coordinates.
    return Response({"default": settings.DEFAULT_PROVIDER, "providers": data,
                     "uncovered_stars": {DR10.key: outside}})


@api_view(["POST"])
@throttle_classes([AnonRateThrottle, HeavyRateThrottle])
def sky_image(request):
    s = SkyImageRequestSerializer(data=request.data)
    s.is_valid(raise_exception=True)
    d = s.validated_data
    result = get_sky_image(d["ra"] % 360, d["dec"], d["fov"], d["rotation"] % 360,
                           d["provider"] or None, d["width"], d["height"])
    content_type = "image/png" if result.data.startswith(b"\x89PNG\r\n\x1a\n") else "image/jpeg"
    resp = HttpResponse(result.data, content_type=content_type)
    resp["X-Provider"] = result.provider.key
    resp["X-Provider-Name"] = _ascii(result.provider.name)
    resp["X-Credit"] = _ascii(result.provider.credit)
    resp["X-Fallback-Used"] = "true" if result.fallback_used else "false"
    if result.fallback_used:
        resp["X-Fallback-Reason"] = result.fallback_reason
        resp["X-Fallback-Message"] = _ascii(result.message)
    resp["Cache-Control"] = "no-store"   # POST responses are never reused by browsers/CDNs
    return resp


def _ascii(text: str) -> str:
    """Keep headers plain ASCII (common symbols spelled out, anything else dropped)."""
    for src, dst in (("≤", "<="), ("≥", ">="), ("°", " deg"), ("’", "'")):
        text = text.replace(src, dst)
    return text.encode("ascii", "ignore").decode()
