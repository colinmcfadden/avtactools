import hashlib
import os
import re
import secrets
import uuid
from datetime import datetime, timedelta

from flask import Blueprint, current_app, jsonify, request
from flask_jwt_extended import create_access_token, get_jwt, get_jwt_identity, jwt_required
from google.auth.transport import requests as google_requests
from google.oauth2 import id_token
from sqlalchemy import func, or_
from sqlalchemy.exc import IntegrityError
from werkzeug.security import check_password_hash, generate_password_hash

import pack_support
import refresh_cookie
import refresh_tokens
from auth_rate_limit import check_rate_limits
from client_header import client_from_request
from security_config import google_client_ids, resolve_client_ip
from email_service import (
    send_new_account_notification,
    send_password_changed_email,
    send_password_reset_email,
    send_verification_email,
    send_welcome_email,
    send_mil_verification_email,
)
from documents import files as document_files
from maplayers import files as map_layer_files
from models import (
    AccountToken,
    AircraftProfile,
    LocalCredential,
    LoginEvent,
    SavedBrief,
    SavedDocument,
    SavedMapLayer,
    SavedThreatSet,
    SavedLZ,
    SavedPointSet,
    SavedOverlay,
    SavedRoute,
    SyncCounter,
    User,
    db,
)
from entitlements import (
    account_active,
    affiliation_ok,
    is_admin,
    is_super_admin,
    resolve_features,
)


auth_bp = Blueprint('auth', __name__)

PASSWORD_MIN_LENGTH = 15
PASSWORD_MAX_LENGTH = 128
VERIFY_PURPOSE = 'verify_email'
RESET_PURPOSE = 'password_reset'
MIL_VERIFY_PURPOSE = 'mil_verify'
MIL_CODE_LIFETIME = timedelta(minutes=30)
EMAIL_PATTERN = re.compile(r"^[^\s@]+@[^\s@]+\.[^\s@]+$")
# Any .mil address (all DoD services), e.g. army.mil, mail.mil, us.army.mil.
MIL_EMAIL_PATTERN = re.compile(r"^[^\s@]+@[^\s@]+\.mil$", re.IGNORECASE)
# Unambiguous code alphabet (no 0/O/1/I) for a typable cross-device code.
_MIL_CODE_ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'
COMMON_WEAK_PASSWORDS = frozenset({
    '123456789012345',
    'adminadminadminadmin',
    'correcthorsebatterystaple',
    'iloveyouiloveyou',
    'letmeinletmeinletmein',
    'password123456',
    'passwordpassword',
    'qwertyqwertyqwerty',
    'welcomecomewelcome',
})
# A valid, deliberately impossible scrypt hash used to make unknown-email and
# Google-only login attempts perform the same expensive password verification
# as local-account attempts. It is a module constant, never generated per call.
DUMMY_PASSWORD_HASH = (
    'scrypt:32768:8:1$ezpz-auth-timing-salt$'
    + ('0' * 128)
)
GENERIC_REGISTER_MESSAGE = (
    "If the address is eligible, a verification email will arrive shortly."
)
GENERIC_RESET_MESSAGE = (
    "If an eligible account exists, an email will arrive shortly."
)


def _now():
    return datetime.utcnow()


def _client_ip():
    return resolve_client_ip(request, os.environ)


def _generate_mil_code():
    return ''.join(secrets.choice(_MIL_CODE_ALPHABET) for _ in range(8))


def _payload():
    body = request.get_json(silent=True)
    return body if isinstance(body, dict) else {}


def _normalize_email(value):
    return str(value or '').strip().casefold()


def _valid_email(email):
    # The deployed User.email column is VARCHAR(120); keep validation aligned
    # until a managed schema migration expands it.
    return 3 <= len(email) <= 120 and EMAIL_PATTERN.fullmatch(email) is not None


def _password_error(password):
    if not isinstance(password, str):
        return "Password is required."
    if len(password) < PASSWORD_MIN_LENGTH:
        return f"Password must be at least {PASSWORD_MIN_LENGTH} characters."
    if len(password) > PASSWORD_MAX_LENGTH:
        return f"Password must be at most {PASSWORD_MAX_LENGTH} characters."
    compact = re.sub(r'\s+', '', password.casefold())
    if compact in COMMON_WEAK_PASSWORDS:
        return "Choose a less common password."
    return None


def _pending_password_hash():
    """Return a valid hash whose random password is never disclosed or stored."""

    return generate_password_hash(secrets.token_urlsafe(48), method='scrypt')


def _rate_limit(scope, email=None):
    limits = {
        'login': ((30, 600), (10, 600)),
        'register': ((10, 3600), (5, 3600)),
        'resend': ((10, 3600), (3, 3600)),
        'forgot': ((10, 3600), (5, 3600)),
        'google': ((30, 600), None),
        # Behind a unit's shared NAT many devices share an address, and every open web tab refreshes
        # about every 13 minutes, so this is generous.
        'refresh': ((300, 600), None),
        'delete_account': ((5, 3600), None),
        'reset': ((20, 3600), None),
        'mil_request': ((10, 3600), None),
        'mil_verify': ((20, 600), None),
    }
    ip_rule, email_rule = limits[scope]
    # Only a declared edge's header is believed; anything else uses the WSGI
    # peer, so a caller-supplied X-Forwarded-For can never buy a fresh bucket.
    peer = _client_ip()
    rules = [(f'{scope}:ip', peer, ip_rule[0], ip_rule[1])]
    if email and email_rule:
        rules.append((f'{scope}:email', email, email_rule[0], email_rule[1]))
    retry_after = check_rate_limits(rules)
    if not retry_after:
        return None

    response = jsonify({
        "status": "error",
        "code": "rate_limited",
        "message": "Too many attempts. Try again later.",
        "error": "Too many attempts. Try again later.",
    })
    response.status_code = 429
    response.headers['Retry-After'] = str(retry_after)
    return response


def _find_user_by_email(email):
    return User.query.filter(func.lower(User.email) == email).first()


def _is_google_identity(user):
    return bool(user.google_id and not user.google_id.startswith('local:'))


def _email_verified(user):
    """Whether the account has proven its sign-in address: a confirmed email link, or Google's word for it."""
    credential = user.local_credential
    if credential is not None:
        return credential.email_verified_at is not None
    return _is_google_identity(user)


def _serialize_user(user):
    credential = user.local_credential
    return {
        "id": user.id,
        "email": user.email,
        "name": user.name,
        "picture": user.picture,
        "email_verified": _email_verified(user),
        "account_status": credential.status if credential else "active",
        "has_password": credential is not None,
        "role": user.role or "user",
        "is_admin": is_admin(user),
        "is_active": account_active(user),
        "features": resolve_features(user),
        # The confirmed address, else the one waiting for its code: the clients' .mil screen,
        # shown only to an account held at the gate, opens on the code step when there is one.
        "mil_email": user.mil_email or user.mil_pending_email,
        "affiliation_verified": user.mil_verified_at is not None,
        "access_ok": affiliation_ok(user),
    }


def _token_hash(raw_token):
    return hashlib.sha256(raw_token.encode('utf-8')).hexdigest()


def _invalidate_tokens(user_id, purpose, used_at=None):
    AccountToken.query.filter_by(
        user_id=user_id,
        purpose=purpose,
        used_at=None,
    ).update({"used_at": used_at or _now()}, synchronize_session=False)


def _create_account_token(user, purpose, lifetime):
    now = _now()
    _invalidate_tokens(user.id, purpose, now)
    raw_token = secrets.token_urlsafe(32)
    db.session.add(AccountToken(
        user_id=user.id,
        purpose=purpose,
        token_hash=_token_hash(raw_token),
        expires_at=now + lifetime,
    ))
    return raw_token


def _find_valid_token(raw_token, purpose):
    if not isinstance(raw_token, str) or not raw_token:
        return None
    return AccountToken.query.filter(
        AccountToken.token_hash == _token_hash(raw_token),
        AccountToken.purpose == purpose,
        AccountToken.used_at.is_(None),
        AccountToken.expires_at > _now(),
    ).first()


def _auth_success(user, method='password'):
    # The configured super-admin is always an active admin; enforce it on every
    # sign-in so the account can't be locked out via the database or dashboard.
    if is_super_admin(user):
        changed = False
        if user.role != 'admin':
            user.role = 'admin'
            changed = True
        if user.is_active is not True:
            user.is_active = True
            changed = True
        if changed:
            db.session.commit()
    elif not account_active(user):
        # Suspended by an admin — refuse to mint a token for any auth method.
        return _error("This account is not available.", 403, "account_unavailable")

    # Record the successful sign-in for the admin per-user login history.
    try:
        db.session.add(LoginEvent(
            user_id=user.id,
            method=method,
            ip=_client_ip(),
            user_agent=(request.headers.get('User-Agent') or '')[:400] or None,
            client=client_from_request(request),
        ))
        db.session.commit()
    except Exception:  # noqa: BLE001 — history is best-effort, never blocks login
        db.session.rollback()

    native_label = refresh_tokens.native_client_label(request)
    if native_label is None and refresh_cookie.requested(request):
        return _web_session_response(user)
    return _token_response(user, native_label)


# A web access token minted by a refresh lives this long. It is kept in the page's memory only, and
# the page refreshes it before it lapses; a sign-in's lives the usual 24 hours, because a browser that
# will not keep the cookie (see refresh_cookie) keeps that token instead, as the web always has.
WEB_ACCESS_LIFETIME = timedelta(minutes=15)


def _web_session_response(user, family=None, refresh_token=None):
    """A web sign-in or refresh: an access token tied to the browser's session, the refresh token as a cookie.

    A sign-in (``family`` unset) starts the session, and ends the one whose cookie it replaces: the
    browser can hold one cookie, so the older family could never be refreshed again and would only
    linger in the account's list of devices.
    """
    credential = user.local_credential
    session_version = credential.session_version if credential else 0
    lifetime = WEB_ACCESS_LIFETIME
    if family is None:
        replaced = refresh_tokens.find(refresh_cookie.presented(request))
        if refresh_cookie.is_web_family(replaced):
            refresh_tokens.revoke_family(replaced.family)
        refresh_token, family = refresh_tokens.issue_family(
            user.id, session_version, refresh_cookie.WEB_CLIENT
        )
        db.session.commit()
        lifetime = current_app.config['JWT_ACCESS_TOKEN_EXPIRES']
    access_token = create_access_token(
        identity=str(user.id),
        additional_claims={"sv": session_version, "sid": family},
        expires_delta=lifetime,
    )
    response = jsonify({
        "status": "success",
        "access_token": access_token,
        "expires_in": int(lifetime.total_seconds()),
        "session": refresh_cookie.SESSION_HEADER_VALUE,
        "user": _serialize_user(user),
    })
    return refresh_cookie.set_on(response, refresh_token, refresh_tokens.REFRESH_LIFETIME)


def _token_response(user, native_label, family=None, refresh_token=None):
    """The sign-in / refresh body: an access token, and for a native app a refresh token.

    A new native sign-in (``family`` unset) starts a device session. A refresh
    passes the family and the already-rotated token, so the same session carries on.
    """
    credential = user.local_credential
    session_version = credential.session_version if credential else 0
    claims = {"sv": session_version}
    body = {"status": "success"}

    if native_label and family is None:
        refresh_token, family = refresh_tokens.issue_family(
            user.id, session_version, native_label
        )
        db.session.commit()
    if native_label and family is not None:
        # `sid` ties the access token to the device session, so signing that
        # device out refuses the token at once rather than when it lapses.
        claims["sid"] = family
        body["refresh_token"] = refresh_token
        body["refresh_expires_in"] = int(refresh_tokens.REFRESH_LIFETIME.total_seconds())

    body["access_token"] = create_access_token(identity=str(user.id), additional_claims=claims)
    body["user"] = _serialize_user(user)
    return jsonify(body)


def _error(message, status_code=400, code=None):
    body = {"status": "error", "message": message, "error": message}
    if code:
        body["code"] = code
    return jsonify(body), status_code


@auth_bp.route('/api/auth/register', methods=['POST'])
def register():
    body = _payload()
    name = str(body.get('name') or '').strip()
    email = _normalize_email(body.get('email'))

    limited = _rate_limit('register', email)
    if limited:
        return limited

    if not name or len(name) > 120:
        return _error("Enter a name between 1 and 120 characters.")
    if not _valid_email(email):
        return _error("Enter a valid email address.")
    raw_token = None
    try:
        user = _find_user_by_email(email)
        if user is None:
            # The compatibility subject satisfies older deployed schemas where
            # google_id is still NOT NULL. It is replaced if Google is linked.
            user = User(
                google_id=f"local:{uuid.uuid4().hex}",
                email=email,
                name=name,
            )
            db.session.add(user)
            db.session.flush()
            user.local_credential = LocalCredential(
                password_hash=_pending_password_hash(),
                status='pending_email',
            )
            raw_token = _create_account_token(
                user, VERIFY_PURPOSE, timedelta(hours=24)
            )
        elif user.local_credential is None and not _is_google_identity(user):
            # Recover an incomplete local record. Passwords for established
            # Google accounts may only be added from a future authenticated
            # account-settings flow; public registration must not attach one.
            user.local_credential = LocalCredential(
                password_hash=_pending_password_hash(),
                status='pending_email',
            )
            db.session.flush()
            raw_token = _create_account_token(
                user, VERIFY_PURPOSE, timedelta(hours=24)
            )
        elif (
            user.local_credential is not None
            and user.local_credential.status == 'pending_email'
        ):
            # Registration is email-first: no caller-chosen password exists
            # until verification, so safely rotate the pending link.
            user.name = name
            raw_token = _create_account_token(
                user, VERIFY_PURPOSE, timedelta(hours=24)
            )

        db.session.commit()
    except IntegrityError:
        # A concurrent request may have created the account first. Preserve the
        # generic response so this endpoint cannot enumerate registered users.
        db.session.rollback()
        current_app.logger.info("Concurrent or duplicate registration for %s", email)
        raw_token = None

    if raw_token:
        send_verification_email(user, raw_token)

    return jsonify({
        "status": "success",
        "message": GENERIC_REGISTER_MESSAGE,
        "requires_verification": True,
    }), 202


@auth_bp.route('/api/auth/login', methods=['POST'])
def password_login():
    body = _payload()
    email = _normalize_email(body.get('email'))
    password = body.get('password')
    limited = _rate_limit('login', email)
    if limited:
        return limited
    user = _find_user_by_email(email) if _valid_email(email) else None
    credential = user.local_credential if user else None
    password_for_check = password if isinstance(password, str) else ''
    password_matches = check_password_hash(
        credential.password_hash if credential else DUMMY_PASSWORD_HASH,
        password_for_check,
    )

    if (
        credential is None
        or not isinstance(password, str)
        or not password_matches
    ):
        return _error("Invalid email or password.", 401, "invalid_credentials")

    # Use the same response as an unknown account. Revealing that an address is
    # specifically awaiting verification would allow account enumeration.
    if credential.status == 'pending_email' or credential.email_verified_at is None:
        return _error("Invalid email or password.", 401, "invalid_credentials")

    if credential.status != 'active':
        return _error("This account is not available.", 403, "account_unavailable")

    credential.last_login_at = _now()
    db.session.commit()
    return _auth_success(user)


@auth_bp.route('/api/auth/verify-email', methods=['POST'])
def verify_email():
    body = _payload()
    token = _find_valid_token(body.get('token'), VERIFY_PURPOSE)
    if token is None or token.user.local_credential is None:
        return _error(
            "This verification link is invalid or has expired.",
            400,
            "invalid_token",
        )
    password_error = _password_error(body.get('password'))
    if password_error:
        return _error(password_error)

    now = _now()
    credential = token.user.local_credential
    credential.password_hash = generate_password_hash(
        body['password'], method='scrypt'
    )
    credential.email_verified_at = now
    credential.status = 'active'
    token.used_at = now
    _invalidate_tokens(token.user_id, VERIFY_PURPOSE, now)
    db.session.commit()

    send_welcome_email(token.user)
    send_new_account_notification(token.user)
    return jsonify({
        "status": "success",
        "message": "Email verified. You can now sign in.",
    })


@auth_bp.route('/api/auth/resend-verification', methods=['POST'])
def resend_verification():
    email = _normalize_email(_payload().get('email'))
    limited = _rate_limit('resend', email)
    if limited:
        return limited
    user = _find_user_by_email(email) if _valid_email(email) else None
    credential = user.local_credential if user else None
    raw_token = None

    if credential is not None and credential.status == 'pending_email':
        latest = AccountToken.query.filter_by(
            user_id=user.id,
            purpose=VERIFY_PURPOSE,
        ).order_by(AccountToken.created_at.desc()).first()
        if latest is None or (_now() - latest.created_at) >= timedelta(seconds=60):
            raw_token = _create_account_token(
                user, VERIFY_PURPOSE, timedelta(hours=24)
            )
            db.session.commit()

    if raw_token:
        send_verification_email(user, raw_token)
    return jsonify({"status": "success", "message": GENERIC_REGISTER_MESSAGE}), 202


@auth_bp.route('/api/auth/forgot-password', methods=['POST'])
def forgot_password():
    email = _normalize_email(_payload().get('email'))
    limited = _rate_limit('forgot', email)
    if limited:
        return limited
    user = _find_user_by_email(email) if _valid_email(email) else None
    credential = user.local_credential if user else None
    raw_token = None

    if (
        credential is not None
        and credential.status == 'active'
        and credential.email_verified_at is not None
    ):
        raw_token = _create_account_token(
            user, RESET_PURPOSE, timedelta(minutes=60)
        )
        db.session.commit()

    if raw_token:
        send_password_reset_email(user, raw_token)
    return jsonify({"status": "success", "message": GENERIC_RESET_MESSAGE}), 202


@auth_bp.route('/api/auth/reset-password', methods=['POST'])
def reset_password():
    body = _payload()
    limited = _rate_limit('reset')
    if limited:
        return limited
    password_error = _password_error(body.get('password'))
    if password_error:
        return _error(password_error)

    token = _find_valid_token(body.get('token'), RESET_PURPOSE)
    if token is None or token.user.local_credential is None:
        return _error(
            "This password reset link is invalid or has expired.",
            400,
            "invalid_token",
        )

    now = _now()
    token.user.local_credential.password_hash = generate_password_hash(
        body['password'], method='scrypt'
    )
    token.user.local_credential.session_version = (
        token.user.local_credential.session_version or 0
    ) + 1
    token.used_at = now
    _invalidate_tokens(token.user_id, RESET_PURPOSE, now)
    db.session.commit()
    send_password_changed_email(token.user)
    return jsonify({
        "status": "success",
        "message": "Password updated. You can now sign in.",
    })


@auth_bp.route('/api/auth/google', methods=['POST'])
def google_auth():
    limited = _rate_limit('google')
    if limited:
        return limited
    token = _payload().get('token')
    # The web, Android and iOS apps each have their own client ID, and an ID
    # token's audience is the one that asked for it. Always a non-empty list
    # here: an empty one rejects everything, and None would skip the check.
    client_ids = google_client_ids(os.environ, current_app.config)
    if not token or not client_ids:
        return _error("Google sign-in is not configured.", 503)

    try:
        idinfo = id_token.verify_oauth2_token(
            token, google_requests.Request(), client_ids
        )
        verified_claim = idinfo.get('email_verified')
        email_is_verified = verified_claim is True or str(
            verified_claim
        ).lower() == 'true'
        email = _normalize_email(idinfo.get('email'))
        google_id = str(idinfo.get('sub') or '')
        if not google_id or not _valid_email(email) or not email_is_verified:
            raise ValueError("Google email is not verified")

        name = str(idinfo.get('name') or 'Pilot').strip()[:120] or 'Pilot'
        picture = idinfo.get('picture')

        created_google_user = False
        activated_pending_google = False
        user = User.query.filter_by(google_id=google_id).first()
        if user is None:
            user = _find_user_by_email(email)
            if user is not None:
                if _is_google_identity(user) and user.google_id != google_id:
                    db.session.rollback()
                    return _error("Unable to link this Google account.", 409)
                user.google_id = google_id
            else:
                user = User(
                    email=email,
                    name=name,
                    google_id=google_id,
                    picture=picture,
                )
                db.session.add(user)
                created_google_user = True

        credential = user.local_credential
        if credential is not None:
            if credential.status == 'suspended':
                db.session.rollback()
                return _error(
                    "This account is not available.", 403, "account_unavailable"
                )
            if (
                credential.status == 'pending_email'
                and credential.email_verified_at is None
            ):
                # A third party can pre-register a victim's email with an
                # attacker-chosen password. A later verified Google login must
                # discard that unproven credential, never activate it.
                _invalidate_tokens(user.id, VERIFY_PURPOSE)
                db.session.delete(credential)
                user.name = name
                activated_pending_google = True
            else:
                credential.last_login_at = _now()

        if picture and user.picture != picture:
            user.picture = picture
        db.session.commit()
        if created_google_user or activated_pending_google:
            send_welcome_email(user)
            send_new_account_notification(user)
        return _auth_success(user, 'google')
    except ValueError:
        db.session.rollback()
        return _error("Invalid Google token.", 401, "invalid_google_token")
    except IntegrityError:
        db.session.rollback()
        return _error("Unable to link this Google account.", 409)
    except Exception:
        db.session.rollback()
        current_app.logger.exception("Google authentication failed")
        return _error("Google authentication is temporarily unavailable.", 503)


@auth_bp.route('/api/auth/refresh', methods=['POST'])
def refresh():
    """Swap a refresh token for a new access token and the next refresh token.

    A native app sends its token in the body and is answered with the next one in
    the body. The web sends none: with ``X-EZPZ-Session: cookie`` it is read from
    the HttpOnly cookie, and the next one goes back as the cookie (refresh_cookie).
    The presented token is spent: using it again is read as a lost response for 30
    seconds and as a copy after that, which signs the device out (see refresh_tokens).
    """
    limited = _rate_limit('refresh')
    if limited:
        return limited

    body_token = _payload().get('refresh_token')
    by_cookie = body_token is None and refresh_cookie.requested(request)

    def refused(message, status, code):
        response, status = _error(message, status, code)
        # A cookie that will never work again is not sent again.
        return (refresh_cookie.clear_on(response) if by_cookie else response), status

    if by_cookie and refresh_cookie.presented(request) is None:
        # Said apart from an expired session: the web asks once after signing in, to learn whether
        # this browser keeps the cookie at all.
        return _error("This browser did not send its session.", 401, "refresh_cookie_missing")

    now = _now()
    found = refresh_tokens.find(refresh_cookie.presented(request) if by_cookie else body_token, now)
    # A token is refreshed only the way its family was issued, so a web family's never leaves its cookie.
    if found is None or refresh_cookie.is_web_family(found) != by_cookie:
        return refused("This session has expired. Sign in again.", 401, "invalid_refresh_token")

    user = found.user
    credential = user.local_credential
    if not account_active(user) or (credential is not None and credential.status == 'suspended'):
        refresh_tokens.revoke_family(found.family, now)
        db.session.commit()
        return refused("This account is not available.", 403, "account_unavailable")
    # A password reset bumps the session version, which ends every device session.
    if found.session_version != (credential.session_version if credential else 0):
        refresh_tokens.revoke_family(found.family, now)
        db.session.commit()
        return refused("This session has expired. Sign in again.", 401, "invalid_refresh_token")

    new_token, failure = refresh_tokens.rotate(found, now)
    db.session.commit()
    if failure:
        return refused("This session has expired. Sign in again.", 401, failure)
    if by_cookie:
        return _web_session_response(user, family=found.family, refresh_token=new_token)
    return _token_response(user, found.client, family=found.family, refresh_token=new_token)


@auth_bp.route('/api/auth/logout', methods=['POST'])
@jwt_required()
def logout():
    """End this device's session. The access token stops working at once, and a web session's cookie goes."""
    refresh_tokens.revoke_family(get_jwt().get('sid'))
    db.session.commit()
    response = jsonify({"status": "success"})
    return refresh_cookie.clear_on(response) if refresh_cookie.presented(request) else response


@auth_bp.route('/api/auth/sessions', methods=['GET'])
@jwt_required()
def list_sessions():
    """The user's signed-in devices, so a lost one can be signed out."""
    sessions = refresh_tokens.list_sessions(
        int(get_jwt_identity()), current_family=get_jwt().get('sid')
    )
    return jsonify({"sessions": sessions})


@auth_bp.route('/api/auth/sessions/<session_id>', methods=['DELETE'])
@jwt_required()
def revoke_session(session_id):
    """Sign one of the user's devices out. Its access token stops working at once."""
    mine = {s['id'] for s in refresh_tokens.list_sessions(int(get_jwt_identity()))}
    if session_id not in mine:
        return _error("No such session.", 404, "session_not_found")
    refresh_tokens.revoke_family(session_id)
    db.session.commit()
    return jsonify({"status": "success"})


def _mil_verified_elsewhere(address, user):
    """Another account that has confirmed ``address`` as its .mil address."""
    return User.query.filter(
        func.lower(User.mil_email) == address,
        User.mil_verified_at.isnot(None),
        User.id != user.id,
    ).first()


def _signs_in_elsewhere(address, user):
    """Another account that signs in with ``address`` and has proven it.

    Invitations sent to that address already reach that account. A sign-up never confirmed
    proves nothing, and counting it would let anyone keep a .mil address from its owner.
    """
    other = User.query.filter(func.lower(User.email) == address, User.id != user.id).first()
    return other if other is not None and _email_verified(other) else None


@auth_bp.route('/api/auth/mil/request', methods=['POST'])
@jwt_required()
def mil_request():
    """Email a short affiliation-verification code to the caller's .mil address."""
    user = db.session.get(User, int(get_jwt_identity()))
    if not user:
        return _error("User not found.", 404)
    limited = _rate_limit('mil_request')
    if limited:
        return limited

    email = _normalize_email(_payload().get('email'))
    if len(email) > 120 or not MIL_EMAIL_PATTERN.fullmatch(email):
        return _error("Enter a valid .mil email address.")

    # A .mil address can clear only one account. Whether another account signs in with it is
    # asked only once the code proves the caller holds the inbox (mil_verify): asked here, it
    # would tell anyone signed in which .mil addresses have an account.
    if _mil_verified_elsewhere(email, user):
        return _error("That .mil address is already verified on another account.", 409)

    # Pending until its code is entered: mil_email, and the clearance, stay as they were, so
    # a request alone never makes this account the address's (pack_support.addresses).
    user.mil_pending_email = email
    code = _generate_mil_code()
    # The one code that is good is the one sent to the address now pending.
    _invalidate_tokens(user.id, MIL_VERIFY_PURPOSE)
    db.session.add(AccountToken(
        user_id=user.id,
        purpose=MIL_VERIFY_PURPOSE,
        token_hash=_token_hash(code),
        expires_at=_now() + MIL_CODE_LIFETIME,
    ))
    db.session.commit()
    send_mil_verification_email(email, code, user.name)
    return jsonify({
        "status": "success",
        "message": "A verification code was sent to your .mil address.",
    }), 202


@auth_bp.route('/api/auth/mil/verify', methods=['POST'])
@jwt_required()
def mil_verify():
    """Confirm the emailed code and mark the account military-affiliation verified."""
    user = db.session.get(User, int(get_jwt_identity()))
    if not user:
        return _error("User not found.", 404)
    limited = _rate_limit('mil_verify')
    if limited:
        return limited

    code = str(_payload().get('code') or '').strip().upper()
    token = _find_valid_token(code, MIL_VERIFY_PURPOSE)
    if token is None or token.user_id != user.id:
        return _error("That code is invalid or has expired.", 400, "invalid_code")

    # The code proves the address it was sent to, which is the one pending (a new request
    # spends every earlier code). With none pending there is nothing for it to prove.
    address = (user.mil_pending_email or '').strip().casefold()
    if not address:
        return _error("That code is invalid or has expired.", 400, "invalid_code")
    if _mil_verified_elsewhere(address, user):
        return _error("That .mil address is already verified on another account.", 409)
    if _signs_in_elsewhere(address, user):
        return _error("That .mil address is another account's sign-in address.", 409)

    now = _now()
    user.mil_email, user.mil_pending_email, user.mil_verified_at = address, None, now
    token.used_at = now
    _invalidate_tokens(user.id, MIL_VERIFY_PURPOSE, now)
    db.session.commit()
    return jsonify({"status": "success", "user": _serialize_user(user)})


def keep_unconfirmed_mil_addresses_pending():
    """Move each .mil address no code confirmed out of ``mil_email``, where the flow once left it. Run at startup.

    Before ``mil_pending_email``, a request wrote its address into ``mil_email`` and left
    ``mil_verified_at`` as it was, so an account that had verified one address and then asked a
    code for another was trusted with the second, code or none. Two kinds of row are left: one
    that never verified, whose ``mil_email`` is only an address asked for; and one that asked a
    code after it last verified (a code spent after, or never spent), whose ``mil_email`` may be
    the address asked for, since which one it verified was never kept. Either way the address
    waits in ``mil_pending_email``, where its code, if still good, confirms it, and
    ``mil_verified_at`` stays, so a cleared account stays cleared.

    Safe on every start: the flow now writes ``mil_email`` only with a confirmed code, a
    verification spends every code then out, and a code asked after it leaves its address
    pending until the next verification. Returns how many accounts it changed.
    """
    never_verified = User.query.filter(User.mil_email.isnot(None), User.mil_verified_at.is_(None)).all()
    asked_since = (
        User.query.join(AccountToken, AccountToken.user_id == User.id)
        .filter(
            User.mil_email.isnot(None),
            User.mil_verified_at.isnot(None),
            User.mil_pending_email.is_(None),
            AccountToken.purpose == MIL_VERIFY_PURPOSE,
            or_(AccountToken.used_at.is_(None), AccountToken.used_at > User.mil_verified_at),
        )
        .all()
    )
    unconfirmed = {user.id: user for user in never_verified + asked_since}
    for user in unconfirmed.values():
        # One already pending was asked later, and its request spent the older one's code.
        user.mil_pending_email = user.mil_pending_email or user.mil_email
        user.mil_email = None
    if unconfirmed:
        db.session.commit()
    return len(unconfirmed)


@auth_bp.route('/api/auth/me', methods=['GET'])
@jwt_required()
def me():
    user = db.session.get(User, int(get_jwt_identity()))
    if not user:
        return _error("User not found.", 404)
    if user.local_credential and user.local_credential.status == 'suspended':
        return _error("This account is not available.", 403)
    if not account_active(user):
        return _error("This account is not available.", 403, "account_unavailable")
    return jsonify(_serialize_user(user))


def _google_proves_identity(user, token):
    """Whether a fresh Google ID token belongs to this account (used to confirm deletion)."""
    client_ids = google_client_ids(os.environ, current_app.config)
    if not token or not client_ids:
        return False
    try:
        idinfo = id_token.verify_oauth2_token(token, google_requests.Request(), client_ids)
    except Exception:  # noqa: BLE001 — any failure to verify is "not proven"
        return False
    verified = idinfo.get('email_verified')
    if not (verified is True or str(verified).lower() == 'true'):
        return False
    subject = str(idinfo.get('sub') or '')
    if _is_google_identity(user):
        return bool(subject) and subject == user.google_id
    return _normalize_email(idinfo.get('email')) == (user.email or '').casefold()


@auth_bp.route('/api/auth/me', methods=['DELETE'])
@jwt_required()
def delete_account():
    """Delete the signed-in account and everything saved under it.

    Required by the app stores for any app that creates accounts. Irreversible,
    so it asks for two things: the word DELETE, and proof the caller is the
    account's owner *now* (the password, or a fresh Google ID token). A token
    alone is not proof: a copied refresh token can mint access tokens, and a
    stranger holding a signed-in phone should not be able to erase the account.

    The super-admin account cannot be deleted, here or anywhere else.
    """
    limited = _rate_limit('delete_account')
    if limited:
        return limited
    user = db.session.get(User, int(get_jwt_identity()))
    if not user:
        return _error("User not found.", 404)
    if is_super_admin(user):
        return _error("The super-admin account can't be deleted.", 403, "super_admin_protected")

    body = _payload()
    if body.get('confirm') != 'DELETE':
        return _error("Type DELETE to confirm.", 400, "confirmation_required")

    credential = user.local_credential
    password = body.get('password')
    if isinstance(password, str) and credential is not None:
        proven = check_password_hash(credential.password_hash, password)
    elif body.get('google_token'):
        proven = _google_proves_identity(user, body.get('google_token'))
    else:
        return _error(
            "Confirm it's you with your password or a fresh Google sign-in.",
            401,
            "reauthentication_required",
        )
    if not proven:
        return _error("That didn't match this account.", 401, "invalid_credentials")

    uid = user.id
    # Packs they own pass to someone else in them, or go when nobody else is.
    # The files their documents name, released once they are gone (docs/DOCUMENTS.md §5.3).
    document_hashes = document_files.hashes_held_by(uid)
    layer_hashes = map_layer_files.hashes_held_by(uid)
    pack_support.release_account(uid)
    SavedRoute.query.filter_by(user_id=uid).delete()
    SavedDocument.query.filter_by(user_id=uid).delete()
    SavedMapLayer.query.filter_by(user_id=uid).delete()
    SavedLZ.query.filter_by(user_id=uid).delete()
    SavedPointSet.query.filter_by(user_id=uid).delete()
    SavedOverlay.query.filter_by(user_id=uid).delete()
    SavedBrief.query.filter_by(user_id=uid).delete()
    SavedThreatSet.query.filter_by(user_id=uid).delete()
    AircraftProfile.query.filter_by(user_id=uid).delete()
    LoginEvent.query.filter_by(user_id=uid).delete()
    SyncCounter.query.filter_by(user_id=uid).delete()
    db.session.delete(user)  # cascades the credential and every account token, refresh tokens included
    db.session.commit()
    document_files.release(document_hashes)
    map_layer_files.release(layer_hashes)
    return jsonify({"status": "success", "message": "Your account has been deleted."})
