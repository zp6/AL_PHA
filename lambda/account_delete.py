"""POST /account/delete — delete the signed-in user's account.

Soft-deletes every row of user-owned data (boards / tasks / tags /
recurring_series and their children via parent filter), invalidates
sync cursors, deletes the Cognito user, and returns 200. The Flutter
client clears its local DB + tokens and routes to the sign-in
screen.

Apple App Store has required an in-app account-deletion path for
any account-creating app since June 30, 2022. Google Play
recommends but doesn't require. This Lambda is the server side of
that requirement (#98 slice).

Out of scope here: 30-day grace period + cancellation email. The
operations team can manually undelete (UPDATE ... SET deleted_at =
NULL) within the backup-retention window (7 days) if a user
contacts us about an accidental deletion. A real grace-period flow
is the right design for public launch and is tracked separately.
"""

import json
import logging

from psycopg2 import sql

import boto3

from shared.auth import ensure_user
from shared.db import commit, execute, rollback
from shared.response import error, success

logger = logging.getLogger()
logger.setLevel(logging.INFO)

# Tables with a `user_id` column AND a `deleted_at` column. Setting
# deleted_at on these tables is sufficient — child tables (markers,
# board_columns, task_notes, subtasks, task_tags, series_tags) are
# filtered server-side by their parent's deleted_at via the existing
# parent-deleted-at guard (#45), so this list intentionally omits
# them.
_USER_OWNED_TABLES = [
    "boards",
    "tasks",
    "tags",
    "recurring_series",
]


def lambda_handler(event, context):
    try:
        user_id = ensure_user(event)
    except PermissionError as e:
        return error(str(e), 401)

    logger.info("account_delete: starting for %s", user_id[:8])

    try:
        # Soft-delete every row of user-owned data.
        for table in _USER_OWNED_TABLES:
            execute(
                sql.SQL(
                    "UPDATE {tbl} SET deleted_at = NOW(), synced_at = NOW() "
                    "WHERE user_id = %s AND deleted_at IS NULL"
                ).format(tbl=sql.Identifier(table)),
                (user_id,),
            )

        # Remove the sync cursors — without this, a later re-sign-up
        # with the same email would inherit cursors from the deleted
        # account and pull the wrong (soft-deleted) data.
        execute(
            "DELETE FROM sync_cursors WHERE user_id = %s",
            (user_id,),
        )

        commit()
        logger.info("account_delete: DB soft-delete complete for %s",
                    user_id[:8])
    except Exception:
        rollback()
        logger.exception("account_delete: DB failure for %s", user_id[:8])
        return error("Failed to delete account data", 500)

    # Now remove the Cognito user. If this fails we've already
    # soft-deleted the data — the user's account is functionally
    # gone from their perspective even if Cognito retains the user
    # row. Manual cleanup is the recovery path; log loudly.
    try:
        cognito = boto3.client("cognito-idp")
        cognito.admin_delete_user(
            UserPoolId=_user_pool_id(event),
            Username=_username(event),
        )
        logger.info("account_delete: Cognito user removed for %s",
                    user_id[:8])
    except Exception as e:
        logger.error(
            "account_delete: Cognito remove FAILED for %s — manual "
            "cleanup required. %s",
            user_id[:8], e,
        )
        return error(
            "Account data deleted, but Cognito removal failed. Please "
            "contact support at bugs@planyr.day.",
            500,
        )

    return success({"deleted": True})


def _user_pool_id(event):
    """Pull the user pool from the JWT issuer claim. Works in any
    deployment where the API Gateway authorizer is wired to a single
    Cognito user pool (which is our case)."""
    claims = event["requestContext"]["authorizer"]["jwt"]["claims"]
    issuer = claims["iss"]
    # iss is like https://cognito-idp.<region>.amazonaws.com/<pool-id>
    return issuer.rsplit("/", 1)[-1]


def _username(event):
    """The 'cognito:username' claim — for our Cognito config this is
    the user's email-as-username. Required as the Username parameter
    for adminDeleteUser."""
    claims = event["requestContext"]["authorizer"]["jwt"]["claims"]
    # Cognito puts the sub here for app clients with USERNAME_AS_EMAIL
    # enabled; cognito:username is the canonical key for both cases.
    return claims.get("cognito:username") or claims["sub"]
