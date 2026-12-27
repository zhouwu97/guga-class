"""完整版发布配置校验；只处理公开验证密钥，不接触签名私钥。"""
import base64
import binascii
import json
from pathlib import Path


def validate_update_config(config):
    if not isinstance(config, dict):
        raise ValueError('更新配置必须是 JSON 对象')
    def public_key(name):
        key = config.get(name)
        try:
            raw = base64.b64decode(key, validate=True) if isinstance(key, str) else b''
        except (ValueError, binascii.Error):
            raw = b''
        if len(raw) != 32:
            raise ValueError(f'完整版 release 必须配置有效的 32 字节 Ed25519 公钥（{name}）')
        return raw

    maintainer = public_key('GUGA_ADAPTER_PUBLIC_KEY')
    if 'GUGA_ADAPTER_CI_PUBLIC_KEY' in config and public_key('GUGA_ADAPTER_CI_PUBLIC_KEY') == maintainer:
        raise ValueError('自动发布须使用独立的适配密钥')
    key_id = config.get('GUGA_ADAPTER_KEY_ID', 'release-1')
    if not isinstance(key_id, str) or not key_id.strip() or key_id == 'adapter-ci-1':
        raise ValueError('GUGA_ADAPTER_KEY_ID 不能为空或使用自动发布的保留名称')
    if config.get('GUGA_EDITION', 'full') != 'full':
        raise ValueError('完整版更新配置不能覆盖为其他发行版')
    return config


def read_update_config(path):
    if path is None:
        raise ValueError('完整版 release 需要 --update-config <公开更新配置.json>，不能发布未配置公钥的安装包')
    try:
        config = json.loads(Path(path).read_text(encoding='utf-8-sig'))
    except (OSError, ValueError) as error:
        raise ValueError('无法读取公开更新配置文件') from error
    return validate_update_config(config)


def decode_dart_defines(encoded):
    result = {}
    for value in encoded.split(','):
        if not value:
            continue
        try:
            name, content = base64.b64decode(value, validate=True).decode('utf-8').split('=', 1)
        except (ValueError, UnicodeError, binascii.Error) as error:
            raise ValueError('dart-defines 格式无效') from error
        result[name] = content
    return result
