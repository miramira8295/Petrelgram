import { describe, expect, it } from '@ohos/hypium';
import { TdClient } from '../main/ets/tdkit/TdClient';
import { TdObject, TdBridge, TdError } from '../main/ets/tdkit/TdTypes';
import {
  buildAddToDownloadsRequest, defaultDownloadQuery, downloadErrorMessage, downloadFileName, extractDownloadThumb,
  parseDownloadCounts, parseDownloadEntry, parseDownloadPage, removeAllDownloads, removeDownload, searchDownloads,
  setAllDownloadsPaused, setDownloadPaused, DownloadQuery
} from '../main/ets/store/DownloadApi';

class FakeBridge implements TdBridge {
  onReceive: (json: string) => void = (): void => {};
  sent: string[] = [];

  init(cb: (json: string) => void): void { this.onReceive = cb; }

  send(json: string): void { this.sent.push(json); }
}

function newClient(bridge: FakeBridge): TdClient {
  const client = new TdClient(bridge);
  client.start();
  return client;
}

function firstRequest(bridge: FakeBridge): TdObject {
  return JSON.parse(bridge.sent[0]) as TdObject;
}

// 回复请求需要带回 @extra，否则 TdClient 无法把响应匹配到 Promise。
function replyOk(bridge: FakeBridge, index: number): void {
  const req = JSON.parse(bridge.sent[index]) as TdObject;
  const res: TdObject = { '@type': 'ok' };
  res['@extra'] = req['@extra'];
  bridge.onReceive(JSON.stringify(res));
}

function fileDownload(fileId: number, paused: boolean, fileName: string): TdObject {
  const document: TdObject = { '@type': 'document', 'file_name': fileName };
  const content: TdObject = { '@type': 'messageDocument', 'document': document };
  const message: TdObject = { '@type': 'message', 'id': fileId * 100, 'chat_id': -42, 'content': content };
  const entry: TdObject = { '@type': 'fileDownload' };
  entry['file_id'] = fileId;
  entry['message'] = message;
  entry['add_date'] = 1700000000;
  entry['complete_date'] = 0;
  entry['is_paused'] = paused;
  return entry;
}

function tdFile(id: number, completed: boolean = false, path: string = ''): TdObject {
  const local: TdObject = { '@type': 'localFile' };
  local['is_downloading_completed'] = completed;
  local['path'] = path;
  const f: TdObject = { '@type': 'file' };
  f['id'] = id;
  f['local'] = local;
  return f;
}

function tdMini(data: string): TdObject {
  const m: TdObject = { '@type': 'minithumbnail' };
  m['data'] = data;
  return m;
}

function tdPhotoSize(w: number, h: number, fileObj: TdObject): TdObject {
  const s: TdObject = { '@type': 'photoSize' };
  s['width'] = w;
  s['height'] = h;
  s['photo'] = fileObj;
  return s;
}

function tdThumb(fileObj: TdObject, formatType: string = ''): TdObject {
  const t: TdObject = { '@type': 'thumbnail' };
  t['file'] = fileObj;
  if (formatType !== '') {
    const fmt: TdObject = { '@type': formatType };
    t['format'] = fmt;
  }
  return t;
}

function tdMsg(content: TdObject, id: number = 0, chatId: number = 0): TdObject {
  const m: TdObject = { '@type': 'message' };
  m['id'] = id;
  m['chat_id'] = chatId;
  m['content'] = content;
  return m;
}

export default function downloadApiTest() {
  describe('DownloadApi', (): void => {
    it('search_request_carries_cursor_and_clamped_limit', 0, (): void => {
      const bridge = new FakeBridge();
      const query: DownloadQuery = defaultDownloadQuery();
      query.query = '报告';
      query.onlyActive = true;
      query.offset = 'cursor-1';
      query.limit = 9999;
      searchDownloads(newClient(bridge), query);
      const req = firstRequest(bridge);
      expect(req['@type'] as string).assertEqual('searchFileDownloads');
      expect(req['query'] as string).assertEqual('报告');
      expect(req['only_active'] as boolean).assertTrue();
      expect(req['only_completed'] as boolean).assertFalse();
      expect(req['offset'] as string).assertEqual('cursor-1');
      expect(req['limit'] as number).assertEqual(200);
    });

    it('toggle_one_download_sends_file_id_and_flag', 0, (): void => {
      const bridge = new FakeBridge();
      setDownloadPaused(newClient(bridge), 77, true);
      const req = firstRequest(bridge);
      expect(req['@type'] as string).assertEqual('toggleDownloadIsPaused');
      expect(req['file_id'] as number).assertEqual(77);
      expect(req['is_paused'] as boolean).assertTrue();
    });

    it('toggle_all_downloads_sends_are_paused', 0, (): void => {
      const bridge = new FakeBridge();
      setAllDownloadsPaused(newClient(bridge), false);
      const req = firstRequest(bridge);
      expect(req['@type'] as string).assertEqual('toggleAllDownloadsArePaused');
      expect(req['are_paused'] as boolean).assertFalse();
    });

    it('remove_download_sends_delete_from_cache', 0, (): void => {
      const bridge = new FakeBridge();
      removeDownload(newClient(bridge), 5, true);
      const req = firstRequest(bridge);
      expect(req['@type'] as string).assertEqual('removeFileFromDownloads');
      expect(req['file_id'] as number).assertEqual(5);
      expect(req['delete_from_cache'] as boolean).assertTrue();
    });

    it('remove_all_downloads_sends_all_three_filters', 0, (): void => {
      const bridge = new FakeBridge();
      removeAllDownloads(newClient(bridge), false, true, false);
      const req = firstRequest(bridge);
      expect(req['@type'] as string).assertEqual('removeAllFilesFromDownloads');
      expect(req['only_active'] as boolean).assertFalse();
      expect(req['only_completed'] as boolean).assertTrue();
      expect(req['delete_from_cache'] as boolean).assertFalse();
    });

    it('add_to_downloads_clamps_priority_into_tdlib_range', 0, (): void => {
      const low = buildAddToDownloadsRequest(1, -42, 900, 0);
      expect(low['priority'] as number).assertEqual(1);
      const high = buildAddToDownloadsRequest(1, -42, 900, 999);
      expect(high['priority'] as number).assertEqual(32);
      expect(high['chat_id'] as number).assertEqual(-42);
      expect(high['message_id'] as number).assertEqual(900);
    });

    it('resolves_with_parsed_page_when_tdlib_answers', 0, async (): Promise<void> => {
      const bridge = new FakeBridge();
      const pending = searchDownloads(newClient(bridge), defaultDownloadQuery());
      const req = firstRequest(bridge);
      const counts: TdObject = {
        '@type': 'downloadedFileCounts', 'active_count': 2, 'paused_count': 1, 'completed_count': 7
      };
      const res: TdObject = { '@type': 'foundFileDownloads' };
      res['total_counts'] = counts;
      res['files'] = [fileDownload(11, false, 'a.pdf'), fileDownload(12, true, 'b.zip')];
      res['next_offset'] = 'cursor-2';
      res['@extra'] = req['@extra'];
      bridge.onReceive(JSON.stringify(res));
      const page = await pending;
      expect(page.counts.activeCount).assertEqual(2);
      expect(page.counts.pausedCount).assertEqual(1);
      expect(page.counts.completedCount).assertEqual(7);
      expect(page.nextOffset).assertEqual('cursor-2');
      expect(page.entries.length).assertEqual(2);
      expect(page.entries[0].fileName).assertEqual('a.pdf');
      expect(page.entries[0].chatId).assertEqual(-42);
      expect(page.entries[0].messageId).assertEqual(1100);
      expect(page.entries[0].isPaused).assertFalse();
      expect(page.entries[1].isPaused).assertTrue();
    });

    it('drops_entries_without_a_usable_file_id', 0, (): void => {
      const res: TdObject = { '@type': 'foundFileDownloads' };
      res['files'] = [fileDownload(0, false, 'ghost.bin'), fileDownload(3, false, 'real.bin')];
      const page = parseDownloadPage(res);
      expect(page.entries.length).assertEqual(1);
      expect(page.entries[0].fileId).assertEqual(3);
      // total_counts/next_offset 缺失时应退化为零值而不是抛错。
      expect(page.nextOffset).assertEqual('');
      expect(page.counts.completedCount).assertEqual(0);
    });

    it('treats_negative_or_missing_counts_as_zero', 0, (): void => {
      const raw: TdObject = { '@type': 'downloadedFileCounts', 'active_count': -3 };
      const counts = parseDownloadCounts(raw);
      expect(counts.activeCount).assertEqual(0);
      expect(counts.pausedCount).assertEqual(0);
      expect(parseDownloadCounts(undefined).completedCount).assertEqual(0);
    });

    it('reads_file_name_from_any_media_kind', 0, (): void => {
      const video: TdObject = { '@type': 'video', 'file_name': 'clip.mp4' };
      const content: TdObject = { '@type': 'messageVideo', 'video': video };
      const message: TdObject = { '@type': 'message', 'content': content };
      expect(downloadFileName(message)).assertEqual('clip.mp4');
      expect(downloadFileName(undefined)).assertEqual('');
      expect(downloadFileName({ '@type': 'message' } as TdObject)).assertEqual('');
    });

    it('maps_known_tdlib_errors_to_chinese_messages', 0, (): void => {
      const gone = new TdError(400, 'FILE_DOWNLOAD_ID_INVALID');
      expect(downloadErrorMessage('暂停', gone)).assertEqual('dl_not_in_list(暂停)');
      const unknown = new TdError(500, 'Boom');
      expect(downloadErrorMessage('移除', unknown)).assertEqual('dl_failed_msg(移除,Boom)');
      const blank = new TdError(500, '');
      expect(downloadErrorMessage('全部暂停', blank)).assertEqual('dl_failed_retry(全部暂停)');
    });

    it('rejects_when_tdlib_returns_an_error', 0, async (): Promise<void> => {
      const bridge = new FakeBridge();
      const pending = setDownloadPaused(newClient(bridge), 9, true);
      const req = firstRequest(bridge);
      const err: TdObject = { '@type': 'error', 'code': 400, 'message': 'FILE_ID_INVALID' };
      err['@extra'] = req['@extra'];
      bridge.onReceive(JSON.stringify(err));
      let message = '';
      try {
        await pending;
      } catch (e) {
        message = downloadErrorMessage('暂停', e as Object);
      }
      expect(message).assertEqual('dl_bad_id(暂停)');
    });

    it('resolves_void_helpers_on_plain_ok', 0, async (): Promise<void> => {
      const bridge = new FakeBridge();
      const client = newClient(bridge);
      const pending = setAllDownloadsPaused(client, true);
      replyOk(bridge, 0);
      await pending;
      expect(bridge.sent.length).assertEqual(1);
    });

    it('extracts_thumbnails_from_all_media_messages', 0, (): void => {
      // photo: prefers locally completed >=120px size over remote sizes
      const photoObj: TdObject = { '@type': 'photo' };
      photoObj['minithumbnail'] = tdMini('PHOTO_MINI');
      const photoSizes: TdObject[] = [
        tdPhotoSize(90, 90, tdFile(10, true, '/p/s.jpg')),
        tdPhotoSize(320, 240, tdFile(11, true, '/p/m.jpg')),
        tdPhotoSize(1280, 960, tdFile(12, false, ''))
      ];
      photoObj['sizes'] = photoSizes;
      const photoContent: TdObject = { '@type': 'messagePhoto' };
      photoContent['photo'] = photoObj;
      const photoThumb = extractDownloadThumb(tdMsg(photoContent));
      expect(photoThumb.fileId).assertEqual(11);
      expect(photoThumb.path).assertEqual('/p/m.jpg');
      expect(photoThumb.miniThumb).assertEqual('data:image/jpeg;base64,PHOTO_MINI');

      // video: cover takes priority over video.thumbnail; otherwise falls back to video.thumbnail + minithumbnail
      const coverPhoto: TdObject = { '@type': 'photo' };
      coverPhoto['minithumbnail'] = tdMini('COVER_MINI');
      const coverSizes: TdObject[] = [tdPhotoSize(320, 180, tdFile(21))];
      coverPhoto['sizes'] = coverSizes;
      const vidWithCover: TdObject = { '@type': 'video' };
      vidWithCover['minithumbnail'] = tdMini('VID_MINI');
      vidWithCover['thumbnail'] = tdThumb(tdFile(22));
      const videoCoverContent: TdObject = { '@type': 'messageVideo' };
      videoCoverContent['cover'] = coverPhoto;
      videoCoverContent['video'] = vidWithCover;
      const coverRes = extractDownloadThumb(tdMsg(videoCoverContent));
      expect(coverRes.fileId).assertEqual(21);
      expect(coverRes.miniThumb).assertEqual('data:image/jpeg;base64,COVER_MINI');

      const vidWithThumb: TdObject = { '@type': 'video' };
      vidWithThumb['minithumbnail'] = tdMini('VID_MINI');
      vidWithThumb['thumbnail'] = tdThumb(tdFile(23), 'thumbnailFormatJpeg');
      const videoThumbContent: TdObject = { '@type': 'messageVideo' };
      videoThumbContent['video'] = vidWithThumb;
      const vidRes = extractDownloadThumb(tdMsg(videoThumbContent));
      expect(vidRes.fileId).assertEqual(23);
      expect(vidRes.miniThumb).assertEqual('data:image/jpeg;base64,VID_MINI');

      // audio: album_cover_thumbnail + album_cover_minithumbnail
      const audioObj: TdObject = { '@type': 'audio' };
      audioObj['album_cover_minithumbnail'] = tdMini('AUDIO_MINI');
      audioObj['album_cover_thumbnail'] = tdThumb(tdFile(31, true, '/a/cover.jpg'));
      const audioContent: TdObject = { '@type': 'messageAudio' };
      audioContent['audio'] = audioObj;
      const audioRes = extractDownloadThumb(tdMsg(audioContent));
      expect(audioRes.fileId).assertEqual(31);
      expect(audioRes.path).assertEqual('/a/cover.jpg');
      expect(audioRes.miniThumb).assertEqual('data:image/jpeg;base64,AUDIO_MINI');

      // document: rejects thumbnailFormatTgs while keeping minithumbnail
      const docObj: TdObject = { '@type': 'document' };
      docObj['minithumbnail'] = tdMini('DOC_MINI');
      docObj['thumbnail'] = tdThumb(tdFile(41), 'thumbnailFormatTgs');
      const docContent: TdObject = { '@type': 'messageDocument' };
      docContent['document'] = docObj;
      const tgsRes = extractDownloadThumb(tdMsg(docContent));
      expect(tgsRes.fileId).assertEqual(0);
      expect(tgsRes.miniThumb).assertEqual('data:image/jpeg;base64,DOC_MINI');

      // animation & video_note
      const animObj: TdObject = { '@type': 'animation' };
      animObj['minithumbnail'] = tdMini('ANIM');
      animObj['thumbnail'] = tdThumb(tdFile(51));
      const animContent: TdObject = { '@type': 'messageAnimation' };
      animContent['animation'] = animObj;
      const animRes = extractDownloadThumb(tdMsg(animContent));
      expect(animRes.fileId).assertEqual(51);
      expect(animRes.miniThumb).assertEqual('data:image/jpeg;base64,ANIM');

      const vnObj: TdObject = { '@type': 'videoNote' };
      vnObj['minithumbnail'] = tdMini('VN');
      vnObj['thumbnail'] = tdThumb(tdFile(61));
      const vnContent: TdObject = { '@type': 'messageVideoNote' };
      vnContent['video_note'] = vnObj;
      const vnRes = extractDownloadThumb(tdMsg(vnContent));
      expect(vnRes.fileId).assertEqual(61);
      expect(vnRes.miniThumb).assertEqual('data:image/jpeg;base64,VN');

      // paidMedia & richMessage matching by fileId
      const pmPhoto: TdObject = { '@type': 'photo' };
      const pmPhotoSizes: TdObject[] = [tdPhotoSize(320, 320, tdFile(70))];
      pmPhoto['sizes'] = pmPhotoSizes;
      const pmItemPhoto: TdObject = { '@type': 'paidMediaPhoto' };
      pmItemPhoto['photo'] = pmPhoto;
      const pmVid: TdObject = { '@type': 'video' };
      pmVid['video'] = tdFile(77);
      pmVid['thumbnail'] = tdThumb(tdFile(71));
      const pmItemVid: TdObject = { '@type': 'paidMediaVideo' };
      pmItemVid['video'] = pmVid;
      const pmMedia: TdObject[] = [pmItemPhoto, pmItemVid];
      const paidContent: TdObject = { '@type': 'messagePaidMedia' };
      paidContent['media'] = pmMedia;
      const paidRes = extractDownloadThumb(tdMsg(paidContent), 77);
      expect(paidRes.fileId).assertEqual(71);

      const richDoc: TdObject = { '@type': 'document' };
      richDoc['document'] = tdFile(88);
      richDoc['thumbnail'] = tdThumb(tdFile(81));
      const richBlock: TdObject = { '@type': 'pageBlockDocument' };
      richBlock['document'] = richDoc;
      const richBlocks: TdObject[] = [richBlock];
      const richInner: TdObject = { '@type': 'richMessage' };
      richInner['blocks'] = richBlocks;
      const richContent: TdObject = { '@type': 'messageRichMessage' };
      richContent['message'] = richInner;
      const richRes = extractDownloadThumb(tdMsg(richContent), 88);
      expect(richRes.fileId).assertEqual(81);
    });

    it('parseDownloadEntry_populates_thumbnail_fields', 0, (): void => {
      const vid: TdObject = { '@type': 'video' };
      vid['file_name'] = 'demo.mp4';
      vid['minithumbnail'] = tdMini('MINI90');
      vid['thumbnail'] = tdThumb(tdFile(91, true, '/t/91.jpg'));
      const content: TdObject = { '@type': 'messageVideo' };
      content['video'] = vid;
      const raw: TdObject = { '@type': 'fileDownload' };
      raw['file_id'] = 90;
      raw['add_date'] = 100;
      raw['complete_date'] = 0;
      raw['is_paused'] = false;
      raw['message'] = tdMsg(content, 500, -10);
      const entry = parseDownloadEntry(raw);
      expect(entry.thumbFileId).assertEqual(91);
      expect(entry.thumbPath).assertEqual('/t/91.jpg');
      expect(entry.miniThumb).assertEqual('data:image/jpeg;base64,MINI90');
    });
  });
}
