"""Confirmed MAX session adapter; no call credential exists until a UI gesture."""
from .call_runtime import CallConfig, CallRuntimeError
from ..protocol.client import AuthenticatedSession, ConnectionState, MaxWriteNotStarted, MaxWriteOutcomeUnknown

# Public application identifier in pinned B92rDWM7.js char2519, not a user secret.
PUBLIC_CALLS_APPLICATION_KEY = 'CNHIJPLGDIHBABABA'


def p2p_calls_enabled(config):
    """WEB DPMqYNCb, serverConfig.get and vse: missing p2p-calls-enabled defaults to true.

    Don't fabricate a server config or endpoint. Preserve explicit restrictions
    and reject malformed flags, including numeric 1 and strings.
    """
    if not isinstance(config, dict):
        return False
    server = config.get('server')
    experiments = config.get('experiments', {})
    if not isinstance(server, dict) or not isinstance(experiments, dict):
        return False
    flag = 'p2p-calls-enabled'
    if server.get(flag, True) is not True:
        return False
    if experiments.get(flag) is not None and experiments[flag] is not True:
        return False
    # Only use the WEB default when MAX supplied the calls service itself.
    return flag in server or bool(server.get('calls-endpoint'))


class MaxCallBackend:
    def __init__(self, service):
        self.service = service
        self.client = service.client
        # A fresh login can reuse the same account, device and transport.
        self._session = getattr(self.client, 'authenticated_session', None)
        self.owner = service._confirmed_profile_id()

    def is_authorized(self):
        session = self._session
        try:
            return (isinstance(session, AuthenticatedSession) and session.device_type == 'WEB' and
                    session.owner_id == self.owner == self.service._confirmed_profile_id() and
                    self.service.store.cache_owner == self.owner and
                    session.device_id == self.service.session.device_id == self.client.device_id and
                    self.service.client is self.client and
                    self.client.state == ConnectionState.CONNECTED and
                    self.client.authenticated_session is session)
        except Exception:
            return False

    def config(self):
        if not self.is_authorized():
            raise CallRuntimeError('Нет подтверждённого соединения MAX.')
        settings = self.service.store.load_config(self.owner)
        if not self.is_authorized():
            raise CallRuntimeError('Сессия MAX изменилась.')
        if not p2p_calls_enabled(settings):
            raise CallRuntimeError('Звонки недоступны в текущей сессии MAX.')
        server = settings['server']
        config = CallConfig(app_version=self.service.settings.web_app_version,
                            api_base_url=server.get('calls-endpoint', ''),
                            api_key=PUBLIC_CALLS_APPLICATION_KEY,
                            domain=server.get('calls-test-domain', ''),
                            fast_hangup=server.get('calls-fast-hangup') is True)
        config.public_dict()
        return config

    def rpc(self, opcode, payload):
        if type(opcode) is not int or opcode not in (158, 78, 166, 167) or not self.is_authorized():
            raise CallRuntimeError('Запрос звонка недоступен.')
        if opcode == 158 and payload is not None:
            raise CallRuntimeError('Некорректный запрос авторизации звонка.')
        # Runtime validates exact fields and binds peer/conversation to the user action.
        # This transport issues one request; it never retries an unknown call start.
        try:
            frame = self.client._write_frame(opcode, payload, expected_session=self._session)
        except MaxWriteNotStarted:
            raise CallRuntimeError('Сессия MAX изменилась до отправки запроса звонка.') from None
        except Exception:
            raise MaxWriteOutcomeUnknown('Результат запроса звонка неизвестен.') from None
        if not self.is_authorized() or getattr(frame, 'auth_context', None) is not self._session:
            raise MaxWriteOutcomeUnknown('Сессия MAX изменилась во время звонка.')
        if not frame.ok:
            raise CallRuntimeError('MAX отклонил запрос звонка.')
        if frame.opcode != opcode or frame.cmd != 1 or not isinstance(frame.decoded, dict):
            raise MaxWriteOutcomeUnknown('MAX не подтвердил ответ звонка.')
        return frame.decoded
