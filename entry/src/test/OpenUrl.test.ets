import { describe, it, expect } from '@ohos/hypium';
import {
  buildExternalWant, isHttpOrHttpsUrl, isHttpsUrl, normalizeExternalUrl, shouldUseOpenLinkFirst
} from '../main/ets/util/openUrl';

export default function openUrlTest() {
  describe('OpenUrl', () => {
    it('preserves_geo_tel_and_mailto_schemes', 0, () => {
      expect(normalizeExternalUrl('geo:31.2,121.4?q=test')).assertEqual('geo:31.2,121.4?q=test');
      expect(normalizeExternalUrl('tel:+8613800000000')).assertEqual('tel:+8613800000000');
      expect(normalizeExternalUrl('mailto:test@example.com')).assertEqual('mailto:test@example.com');
    });
    it('adds_https_only_to_bare_web_addresses', 0, () => {
      expect(normalizeExternalUrl('example.com/path')).assertEqual('https://example.com/path');
      expect(normalizeExternalUrl('https://example.com')).assertEqual('https://example.com');
    });
    it('distinguishes_http_and_https_urls', 0, () => {
      expect(isHttpOrHttpsUrl('https://x.com/test')).assertTrue();
      expect(isHttpOrHttpsUrl('  HTTP://example.com/a ')).assertTrue();
      expect(isHttpOrHttpsUrl('tel:+8613800000000')).assertFalse();
      expect(isHttpOrHttpsUrl('tg://resolve?domain=telegram')).assertFalse();
      expect(isHttpOrHttpsUrl('')).assertFalse();
      expect(isHttpsUrl('HTTPS://www.pixiv.net/artworks/1')).assertTrue();
      expect(isHttpsUrl('http://example.com')).assertFalse();
    });
    it('uses_open_link_only_for_authority_schemes', 0, () => {
      expect(shouldUseOpenLinkFirst('https://x.com/a')).assertTrue();
      expect(shouldUseOpenLinkFirst('http://example.com')).assertTrue();
      expect(shouldUseOpenLinkFirst('pixez://illust/1')).assertTrue();
      expect(shouldUseOpenLinkFirst('harmonyx://status/1')).assertTrue();
      expect(shouldUseOpenLinkFirst('tel:+8613800000000')).assertFalse();
      expect(shouldUseOpenLinkFirst('mailto:a@b.com')).assertFalse();
      expect(shouldUseOpenLinkFirst('geo:31.2,121.4')).assertFalse();
      expect(shouldUseOpenLinkFirst('')).assertFalse();
    });
    it('adds_browsable_entity_only_to_web_wants', 0, () => {
      const webWant = buildExternalWant('https://x.com/a');
      expect(webWant.action).assertEqual('ohos.want.action.viewData');
      expect(webWant.uri).assertEqual('https://x.com/a');
      expect(webWant.entities !== undefined && webWant.entities.includes('entity.system.browsable')).assertTrue();

      const telWant = buildExternalWant('tel:+8613800000000');
      expect(telWant.action).assertEqual('ohos.want.action.viewData');
      expect(telWant.uri).assertEqual('tel:+8613800000000');
      expect(telWant.entities === undefined).assertTrue();
    });
  });
}
