"""Every router of the app, in the order the app registers them."""

from fastapi import APIRouter

from app.routers.app_info import router as app_info_router
from app.routers.auth import router as auth_router
from app.routers.batch_edit import router as batch_edit_router
from app.routers.catalog import router as catalog_router
from app.routers.deletions import router as deletions_router
from app.routers.duplicates import router as duplicates_router
from app.routers.history import router as history_router
from app.routers.jobs import router as jobs_router
from app.routers.lastfm import router as lastfm_router
from app.routers.streaming import router as streaming_router
from app.routers.tracks import router as tracks_router
from app.routers.uploads import router as uploads_router

ALL_ROUTERS: tuple[APIRouter, ...] = (
    uploads_router,
    deletions_router,
    duplicates_router,
    history_router,
    auth_router,
    lastfm_router,
    catalog_router,
    streaming_router,
    app_info_router,
    batch_edit_router,
    tracks_router,
    jobs_router,
)
