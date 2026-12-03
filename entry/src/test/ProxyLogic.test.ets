import { describe, it, expect } from '@ohos/hypium';
import { TdObject } from '../main/ets/tdkit/TdTypes';
import {
  PROXY_HTTP, PROXY_MTPROTO, PROXY_SOCKS5, PROXY_WEB, ProxyEntry,
  proxyEntryFromAddedObject, proxyObjectOf, proxyTypeLabel
} from '../main/ets/store/ProxyApi';
import {
  parseProxyPort, proxyActionErrorText, proxyConnectionText,
  proxyFormError, sameProxyConfiguration, enabledProxyConnected, isIpLiteral
} from '../main/ets/util/proxyLogic';
import { expandIpv6, parseTarget } from '../main/ets/services/WebProxyBridge';

function entry(type: string): ProxyEntry {
  return {
    id: 7, server: 'proxy.example.com', port: 443, type: type,
    username: 'user', password: 'pass', secret: 'secret', httpOnly: false,
    lastUsedDate: 100, isEnabled: false
  };
}

export default function proxyLogicTest() {
  describe('ProxyLogic', (): void => {
    it('accepts_only_strict_valid_ports', 0, (): void => {
      expect(parseProxyPort('443')).assertEqual(443);
      expect(parseProxyPort(' 1080 ')).assertEqual(1080);
      expect(parseProxyPort('80abc')).assertEqual(0);
      expect(parseProxyPort('0')).assertEqual(0);
      expect(parseProxyPort('65536')).assertEqual(0);
    });

    it('validates_required_proxy_fields', 0, (): void => {
      expect(proxyFormError('', '443', PROXY_SOCKS5, '')).assertEqual('proxy_server_required');
      expect(proxyFormError('host', 'abc', PROXY_SOCKS5, ''))
        .assertEqual('proxy_port_invalid');
      expect(proxyFormError('host', '443', PROXY_MTPROTO, ''))
        .assertEqual('proxy_secret_required');
      expect(proxyFormError('host', '443', PROXY_MTPROTO, 'secret')).assertEqual('');
    });

    it('preserves_http_only_and_added_proxy_metadata', 0, (): void => {
      const httpType: TdObject = {
        '@type': PROXY_HTTP, 'username': 'u', 'password': 'p', 'http_only': true
      };
      const proxy: TdObject = {
        '@type': 'proxy', 'server': 'http.example.com', 'port': 8080, 'type': httpType
      };
      const added: TdObject = {
        '@type': 'addedProxy', 'id': 12, 'last_used_date': 99,
        'is_enabled': true, 'proxy': proxy
      };
      const parsed = proxyEntryFromAddedObject(added);
      expect(parsed.id).assertEqual(12);
      expect(parsed.httpOnly).assertTrue();
      expect(parsed.lastUsedDate).assertEqual(99);
      expect(parsed.isEnabled).assertTrue();

      const encoded = proxyObjectOf(parsed);
      const encodedType = encoded['type'] as TdObject;
      expect(encodedType['http_only'] as boolean).assertTrue();
      expect(encodedType['username'] as string).assertEqual('u');
    });

    it('detects_duplicates_without_mixing_proxy_types', 0, (): void => {
      const first = entry(PROXY_SOCKS5);
      const duplicate = entry(PROXY_SOCKS5);
      duplicate.id = 8;
      duplicate.server = 'PROXY.EXAMPLE.COM';
      expect(sameProxyConfiguration(first, duplicate)).assertTrue();
      duplicate.type = PROXY_HTTP;
      expect(sameProxyConfiguration(first, duplicate)).assertFalse();
    });

    it('maps_connection_and_action_states', 0, (): void => {
      expect(proxyConnectionText('connectionStateReady', true)).assertEqual('proxy_state_connected');
      expect(proxyConnectionText('connectionStateReady', false)).assertEqual('proxy_state_direct');
      expect(proxyConnectionText('connectionStateConnectingToProxy', true))
        .assertEqual('proxy_state_connecting_proxy');
      expect(proxyActionErrorText('request timeout', '启用代理'))
        .assertEqual('proxy_error_timeout(启用代理)');
    });
    // issue #31：pingProxy 对某些代理报错但实际可用；启用中的代理以连接状态为准。
    it('启用中的代理连上了就算可用，ping 报错不算数', 0, (): void => {
      expect(enabledProxyConnected(true, 'connectionStateReady')).assertTrue();
      expect(enabledProxyConnected(true, 'connectionStateUpdating')).assertTrue();
    });
    it('没连上、或不是启用中的那个，都不算', 0, (): void => {
      expect(enabledProxyConnected(true, 'connectionStateConnectingToProxy')).assertFalse();
      expect(enabledProxyConnected(true, 'connectionStateWaitingForNetwork')).assertFalse();
      expect(enabledProxyConnected(true, '')).assertFalse();
      expect(enabledProxyConnected(false, 'connectionStateReady')).assertFalse();
    });
    it('IP 字面量不走 DNS', 0, (): void => {
      expect(isIpLiteral('1.2.3.4')).assertTrue();
      expect(isIpLiteral('2001:db8::1')).assertTrue();
      expect(isIpLiteral('proxy.example.com')).assertFalse();
      expect(isIpLiteral('1.2.3')).assertFalse();
    });

    it('encodes_and_decodes_native_proxyTypeWeb', 0, (): void => {
      const webType: TdObject = {
        '@type': PROXY_WEB, 'path': 'edge/v1', 'secret': 'dd0123456789abcdef0123456789abcdef'
      };
      const proxy: TdObject = {
        '@type': 'proxy', 'server': 'web.example.com', 'port': 443, 'type': webType
      };
      const added: TdObject = {
        '@type': 'addedProxy', 'id': 21, 'last_used_date': 55,
        'is_enabled': true, 'proxy': proxy
      };
      const parsed = proxyEntryFromAddedObject(added);
      expect(parsed.type).assertEqual(PROXY_WEB);
      expect(parsed.server).assertEqual('web.example.com');
      expect(parsed.port).assertEqual(443);
      expect(parsed.path ?? '').assertEqual('edge/v1');
      expect(parsed.secret).assertEqual('dd0123456789abcdef0123456789abcdef');
      expect(proxyTypeLabel(PROXY_WEB)).assertEqual('WEB');

      const encoded = proxyObjectOf(parsed);
      expect(encoded['port'] as number).assertEqual(443);
      const encodedType = encoded['type'] as TdObject;
      expect(encodedType['@type'] as string).assertEqual(PROXY_WEB);
      expect(encodedType['path'] as string).assertEqual('edge/v1');
      expect(encodedType['secret'] as string).assertEqual('dd0123456789abcdef0123456789abcdef');

      const other: ProxyEntry = {
        id: 22, server: 'web.example.com', port: 443, type: PROXY_WEB,
        username: '', password: '', secret: 'dd0123456789abcdef0123456789abcdef',
        path: 'edge/v2', httpOnly: false, lastUsedDate: 0, isEnabled: false
      };
      expect(sameProxyConfiguration(parsed, other)).assertFalse();
      other.path = 'edge/v1';
      expect(sameProxyConfiguration(parsed, other)).assertTrue();
    });

    it('deduplicates_bracketed_and_bare_ipv6_proxies', 0, (): void => {
      const bare = entry(PROXY_SOCKS5);
      bare.server = '2001:db8::1';
      const bracketed = entry(PROXY_SOCKS5);
      bracketed.id = 9;
      bracketed.server = ' [2001:DB8::1] ';
      expect(sameProxyConfiguration(bare, bracketed)).assertTrue();
    });

    it('web_bridge_parses_ipv6_connect_and_http_targets', 0, (): void => {
      const connect = parseTarget('CONNECT [2001:db8::1]:443 HTTP/1.1\r\nHost: [2001:db8::1]:443\r\n\r\n');
      expect(connect !== null).assertTrue();
      if (connect !== null) {
        expect(connect.isConnect).assertTrue();
        expect(connect.host).assertEqual('2001:db8::1');
        expect(connect.port).assertEqual(443);
      }
      const httpPort = parseTarget('GET http://[2001:db8::1]:8080/hello HTTP/1.1\r\nHost: [2001:db8::1]:8080\r\n\r\n');
      expect(httpPort !== null).assertTrue();
      if (httpPort !== null) {
        expect(httpPort.isConnect).assertFalse();
        expect(httpPort.host).assertEqual('2001:db8::1');
        expect(httpPort.port).assertEqual(8080);
      }
      const httpDefault = parseTarget('GET http://[2001:db8::1]/ping HTTP/1.1\r\nHost: [2001:db8::1]\r\n\r\n');
      expect(httpDefault !== null).assertTrue();
      if (httpDefault !== null) {
        expect(httpDefault.host).assertEqual('2001:db8::1');
        expect(httpDefault.port).assertEqual(80);
      }
    });

    it('web_bridge_expands_compressed_zone_and_ipv4_mapped_ipv6', 0, (): void => {
      const plain = expandIpv6('2001:db8::1');
      expect(plain.length).assertEqual(16);
      expect(plain.join(',')).assertEqual('32,1,13,184,0,0,0,0,0,0,0,0,0,0,0,1');

      const zoned = expandIpv6('[fe80::1%eth0]');
      expect(zoned.length).assertEqual(16);
      expect(zoned.join(',')).assertEqual('254,128,0,0,0,0,0,0,0,0,0,0,0,0,0,1');

      const mapped = expandIpv6('::ffff:192.0.2.128');
      expect(mapped.length).assertEqual(16);
      expect(mapped.join(',')).assertEqual('0,0,0,0,0,0,0,0,0,0,255,255,192,0,2,128');
    });
  });
}
