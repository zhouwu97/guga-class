"""供 Xcode release 阶段使用，直接构建也必须通过公钥校验。"""
import os
import sys
from update_config import decode_dart_defines, validate_update_config


def main():
    if not os.environ.get('CONFIGURATION', '').lower().startswith('release'):
        return
    try:
        defines = decode_dart_defines(os.environ.get('DART_DEFINES', ''))
        if defines.get('GUGA_EDITION') == 'full':
            validate_update_config(defines)
    except ValueError as error:
        raise SystemExit(str(error))


if __name__ == '__main__':
    main()
