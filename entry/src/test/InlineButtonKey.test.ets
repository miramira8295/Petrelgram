import { describe, expect, it } from '@ohos/hypium';
import { InlineBtn, parseInlineKeyboard } from '../main/ets/store/MessageEntry';
import { TdObject } from '../main/ets/tdkit/TdTypes';
import { inlineButtonKey, inlineButtonRowKey } from '../main/ets/util/inlineButtonKey';

function button(url: string, callbackData: string, isGame: boolean, style: string = ''): InlineBtn {
  return { text: '查看', url, callbackData, isGame, style };
}

export default function inlineButtonKeyTest() {
  describe('inlineButtonKey', () => {
    it('同名按钮换链接时内外两层键都变化', 0, (): void => {
      const before: InlineBtn[] = [button('https://a.example', '', false)];
      const after: InlineBtn[] = [button('https://b.example', '', false)];
      expect(inlineButtonKey(0, 0, before[0]) === inlineButtonKey(0, 0, after[0])).assertFalse();
      expect(inlineButtonRowKey(0, before) === inlineButtonRowKey(0, after)).assertFalse();
    });

    it('回调、游戏分支和样式都属于身份', 0, (): void => {
      const base: InlineBtn = button('', 'one', false, '');
      expect(inlineButtonKey(0, 0, base) ===
        inlineButtonKey(0, 0, button('', 'two', false, ''))).assertFalse();
      expect(inlineButtonKey(0, 0, base) ===
        inlineButtonKey(0, 0, button('', 'one', true, ''))).assertFalse();
      expect(inlineButtonKey(0, 0, base) ===
        inlineButtonKey(0, 0, button('', 'one', false, 'danger'))).assertFalse();
    });

    it('相同按钮保持稳定键', 0, (): void => {
      const row: InlineBtn[] = [button('https://a.example', '', false, 'primary')];
      expect(inlineButtonRowKey(2, row)).assertEqual(inlineButtonRowKey(2, row));
    });

    it('复制按钮载荷属于身份并正确解析', 0, (): void => {
      const markup = JSON.parse('{"@type":"replyMarkupInlineKeyboard","rows":[[' +
        '{"text":"一键复制口令","type":{"@type":"inlineKeyboardButtonTypeCopyText","text":"token-A"}},' +
        '{"text":"一键复制口令","type":{"@type":"inlineKeyboardButtonTypeCopyText","copy_text":"token-B"}}]]}') as TdObject;
      const rows = parseInlineKeyboard(markup);
      expect(rows.length).assertEqual(1);
      expect(rows[0].length).assertEqual(2);
      expect(rows[0][0].copyText).assertEqual('token-A');
      expect(rows[0][1].copyText).assertEqual('token-B');
      expect(inlineButtonKey(0, 0, rows[0][0]) === inlineButtonKey(0, 0, rows[0][1])).assertFalse();
      expect(inlineButtonRowKey(0, [rows[0][0]]) === inlineButtonRowKey(0, [rows[0][1]])).assertFalse();
    });
  });
}
