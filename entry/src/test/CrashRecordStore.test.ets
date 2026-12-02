import { describe, expect, it } from '@ohos/hypium';
import { structuralNativeCrashDetails } from '../main/ets/services/crashRecordStore';

export default function crashRecordStoreTest(): void {
  describe('CrashRecordStore', (): void => {
    it('keeps only structural native crash details', 0, (): void => {
      const log: string = [
        'Page switch history:',
        '  /ets/pages/Index:ChatPage',
        'Reason:Signal:SIGTRAP(TRAP_BRKPT)',
        'LastFatalMessage:may double free',
        'Fault thread info:',
        'Tid:39837, Name:petrelgram',
        '#00 pc 123 /system/lib64/librosen_text.z.so(TextPattern)',
        '#01 at aboutToBeDeleted entry (entry/src/main/ets/pages/chat/ChatPage.ets:291:2)',
        'Registers:',
        'x0:secret-register-value',
        'HiLog:',
        'private chat text'
      ].join('\n');
      const details = structuralNativeCrashDetails(log);
      expect(details.message).assertEqual('may double free');
      expect(details.stack.indexOf('ChatPage.ets') >= 0).assertTrue();
      expect(details.stack.indexOf('private chat text') < 0).assertTrue();
      expect(details.stack.indexOf('secret-register-value') < 0).assertTrue();
      expect(details.stack.indexOf('Page switch history') < 0).assertTrue();
    });

    it('falls back to the signal reason', 0, (): void => {
      const details = structuralNativeCrashDetails(
        'Reason:Signal:SIGABRT\nFault thread info:\nTid:1\n#00 pc 1 libentry.so\nOther thread info:'
      );
      expect(details.message).assertEqual('Signal:SIGABRT');
      expect(details.stack.indexOf('#00 pc 1 libentry.so') >= 0).assertTrue();
    });

    it('retains only the fixed database category from the matching native abort', 0, (): void => {
      const reason = 'Signal:SIGABRT';
      const marker = 'TDLib SQLite write transaction BUSY';
      const header = 'Reason:' + reason + '\nLastFatalMessage:[TDLib] ' + marker + ' /data/private\n';
      const frames = 'Fault thread info:\n#02 pc 1 /libs/libtdjson.so(build-id)\n';
      expect(structuralNativeCrashDetails(header + frames).message).assertEqual(marker);
      expect(structuralNativeCrashDetails(header + frames.replace('libtdjson', 'libentry')).message).assertEqual(reason);
      expect(structuralNativeCrashDetails(header.replace('SIGABRT', 'SIGSEGV') + frames).message).assertEqual('Signal:SIGSEGV');
      expect(structuralNativeCrashDetails(header.replace('BUSY', 'unrecognized') + frames).message).assertEqual(reason);
      expect(structuralNativeCrashDetails('Reason:' + reason + '\nHiLog:\n' + header + frames).message).assertEqual(reason);
    });
  });
}
