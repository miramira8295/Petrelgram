import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
const imported=await import(process.env.TYPESCRIPT_MODULE||'typescript'),ts=imported.default||imported;
const ctx=vm.createContext({});
function load(path,names){const s=fs.readFileSync(path,'utf8').replace(/^import\s[\s\S]*?;\r?\n/gm,'').replace(/\bexport /g,'');vm.runInContext(ts.transpileModule(s+names.map(n=>`\nglobalThis.${n}=${n};`).join(''),{compilerOptions:{target:ts.ScriptTarget.ES2020}}).outputText,ctx);}
load('entry/src/main/ets/util/richMessage.ets',['flattenRichMessage']);
const text=t=>({'@type':'richTextPlain',text:t}),wrap=(type,inner,extra={})=>({'@type':type,text:inner,...extra}),para=t=>({'@type':'pageBlockParagraph',text:typeof t==='string'?text(t):t}),message=blocks=>({'@type':'messageRichMessage',message:{blocks}}),plain=v=>JSON.parse(JSON.stringify(v));
// Frozen reference of the earlier, shallow recursive behavior. It is used only
// on small supported documents; the production path below never calls it.
const styles=new Map([['richTextBold','textEntityTypeBold'],['richTextItalic','textEntityTypeItalic'],['richTextUnderline','textEntityTypeUnderline'],['richTextStrikethrough','textEntityTypeStrikethrough'],['richTextFixed','textEntityTypeCode'],['richTextMarked','textEntityTypeUnderline'],['richTextUrl','textEntityTypeTextUrl'],['richTextEmailAddress','textEntityTypeEmailAddress'],['richTextPhoneNumber','textEntityTypePhoneNumber']]);
const headings=['pageBlockTitle','pageBlockSubtitle','pageBlockHeader','pageBlockSubheader','pageBlockSectionHeading','pageBlockKicker'];
function oldFlatten(content){const out=[],entities=[];function entity(kind,start,end,url=''){const type={'@type':kind};if(url)type.url=url;entities.push({'@type':'textEntity',offset:start,length:end-start,type});}function rich(node,at,url=''){if(node===undefined)return at;const type=node['@type']??'';if(type==='richTextPlain'){const s=node.text??'';if(s)out.push(s);return at+s.length;}if(type==='richTexts'){for(const child of node.texts??[])at=rich(child,at,url);return at;}const kind=styles.get(type),next=type==='richTextUrl'?node.url??'':url,end=rich(node.text,at,next);if(end>at){if(kind)entity(kind,at,end,kind==='textEntityTypeTextUrl'?next:'');else if(type==='richTextUrl'&&next)entity('textEntityTypeTextUrl',at,end,next);}return end;}function blocks(nodes,at){for(const b of nodes){if(at>0){out.push('\n');at++;}const type=b['@type'];if(type==='pageBlockBlockQuote'||type==='pageBlockPullQuote'){const start=at;at=(b.blocks??[]).length?blocks(b.blocks,at):rich(b.text,at);if(at>start)entity('textEntityTypeBlockQuote',start,at);}else if(type==='pageBlockPreformatted'){const start=at;at=rich(b.text,at);if(at>start)entity('textEntityTypePre',start,at);}else if(type==='pageBlockList'){for(const item of b.items??[])at=blocks(item.page_blocks??[],at);}else{const start=at;at=rich(b.text,at);if(at>start&&headings.includes(type))entity('textEntityTypeBold',start,at);}}return at;}blocks(content.message?.blocks??[],0);entities.sort((a,b)=>a.offset-b.offset||b.length-a.length);return{text:out.join(''),entities};}
let seed=734781;const rand=n=>{seed=(Math.imul(seed,1664525)+1013904223)>>>0;return seed%n;};const kinds=[...styles.keys(),'richTextUnknown'];
function rich(depth){if(depth===0||rand(3)===0)return text(['甲','🙂','ab','', '\n','e\u0301'][rand(6)]);if(rand(3)===0)return{'@type':'richTexts',texts:Array.from({length:rand(4)},()=>rich(depth-1))};const type=kinds[rand(kinds.length)];return wrap(type,rich(depth-1),type==='richTextUrl'?{url:['https://a.test','https://b.test',''][rand(3)]}:{});}
function block(depth){const choice=depth===0?rand(3):rand(6);if(choice===0)return para(rich(4));if(choice===1)return{'@type':headings[rand(headings.length)],text:rich(3)};if(choice===2)return{'@type':'pageBlockPreformatted',text:rich(3)};if(choice===3)return{'@type':rand(2)?'pageBlockBlockQuote':'pageBlockPullQuote',blocks:Array.from({length:rand(3)},()=>block(depth-1)),text:rich(2)};if(choice===4)return{'@type':'pageBlockList',items:Array.from({length:rand(3)},()=>({page_blocks:Array.from({length:rand(3)},()=>block(depth-1))}))};return{'@type':rand(2)?'pageBlockTable':'pageBlockPhoto',text:rich(2)};}
for(let i=0;i<3000;i++){const input=message(Array.from({length:1+rand(4)},()=>block(3)));assert.deepEqual(plain(ctx.flattenRichMessage(input)),oldFlatten(input),`legacy semantic fixture ${i}`);}
const custom={'@type':'richTextCustomEmoji',alternative_text:'👨‍👩‍👧‍👦',custom_emoji_id:'9007199254740993123'},spoiler=message([para({'@type':'richTexts',texts:[text('before '),wrap('richTextSpoiler',wrap('richTextBold',custom)),text(' tail')]})]);const emoji=ctx.flattenRichMessage(spoiler);assert.equal(emoji.text,'before 👨‍👩‍👧‍👦 tail');assert.deepEqual(Array.from(emoji.entities,e=>e.type['@type']),['textEntityTypeCustomEmoji','textEntityTypeBold','textEntityTypeSpoiler']);for(const e of emoji.entities){assert.equal(e.offset,7);assert.equal(e.length,11);assert.equal(emoji.text.slice(e.offset,e.offset+e.length),'👨‍👩‍👧‍👦');}assert.equal(emoji.entities[0].type.custom_emoji_id,custom.custom_emoji_id);
const structures=message([{'@type':'pageBlockTitle',title:text('Header')},{'@type':'pageBlockBlockQuote',blocks:[para('quoted')],credit:text('credit')},{'@type':'pageBlockTable',cells:[[{text:text('A'),is_header:true},{text:wrap('richTextItalic',text('B'))}],[{text:text('C')},{text:text('')}]],caption:text('Table caption')},{'@type':'pageBlockPhoto',caption:{text:text('Media'),credit:text('Media credit')}},{'@type':'pageBlockList',items:[{blocks:[para('item')]}]},{'@type':'pageBlockDetails',header:text('Details'),blocks:[{'@type':'pageBlockCover',cover:para('covered')}]},para('end')]);const structure=ctx.flattenRichMessage(structures);assert.equal(structure.text,'Header\n\nquoted\ncredit\nA\tB\nC\t\nTable caption\nMedia\nMedia credit\n\nitem\nDetails\ncovered\nend');assert.ok(structure.entities.some(e=>e.type['@type']==='textEntityTypeBold'&&structure.text.slice(e.offset,e.offset+e.length)==='A'));
const shared=wrap('richTextBold',text('same'));assert.equal(ctx.flattenRichMessage(message([para({'@type':'richTexts',texts:[shared,text('/'),shared]})])).text,'same/same');const cyclic=wrap('richTextBold',undefined);cyclic.text=cyclic;assert.deepEqual(plain(ctx.flattenRichMessage(message([para(cyclic)]))),{text:'',entities:[]});const captionCycle=wrap('richTextUnknown',undefined);captionCycle.text=captionCycle;assert.deepEqual(plain(ctx.flattenRichMessage(message([para('before'),{'@type':'pageBlockPhoto',caption:{text:captionCycle}}]))),{text:'',entities:[]});
// No comparison sort is needed: entities are emitted from monotonic start
// buckets, with equal-range postorder ties preserved by a linear group reversal.
vm.runInContext('Array.prototype.sort = function(){throw new Error("unexpected entity comparison sort");};',ctx);
let deep=text('leaf');for(let i=0;i<50000;i++)deep=wrap(i%2?'richTextBold':'richTextItalic',deep);const deepInput=message([para(deep)]),deepFlat=ctx.flattenRichMessage(deepInput);assert.equal(deepFlat.text,'leaf');assert.equal(deepFlat.entities.length,50000);for(let i=0;i<1000;i++)assert.equal(ctx.flattenRichMessage(deepInput),deepFlat,'immutable snapshot cache avoids repeated full walk');
let nested=para('last');for(let i=0;i<10000;i++)nested={'@type':'pageBlockList',items:[{blocks:[nested]}]};const blockInput=message([nested]);assert.equal(ctx.flattenRichMessage(blockInput).text,'last');
// This is the real ingestion entry, not only the isolated drawn compiler. Its
// rich branch must finish flattening before it can hand blocks to drawn layout.
Object.assign(ctx,{str:key=>key,plural:key=>key,formatPreview:()=>'',logI(){},logW(){},decimalUpTo:String,usd:String,remoteUniqueIdOf:()=>'',stickerSetIdOf:()=>'',audioCoverMiniUrl:()=>'',parseChecklist:()=>null});
load('entry/src/main/ets/util/formatMsgContent.ets',['formatMsgContent']);const built=ctx.formatMsgContent({content:deepInput});assert.equal(built.contentType,'richMessage');assert.equal(built.text,'leaf');assert.equal(built.entities.length,50000);assert.equal(built.richBlocks,deepInput.message.blocks);const deepBlocks=ctx.formatMsgContent({content:blockInput});assert.equal(deepBlocks.contentType,'richMessage');assert.equal(deepBlocks.text,'last');
// Exercise the actual history/push row constructor as well. This catches
// regressions hidden by testing only richMessage or drawn source preparation.
Object.assign(ctx,{SERVICE_LABEL_KEYS:{},webAppUrlOf:()=>'',buttonStyleOf:()=>'',monthDayTime:()=>'',linkNamesInLabel:()=>[]});
load('entry/src/main/ets/util/avatarInitial.ets',['avatarInitialOf']);
load('entry/src/main/ets/store/MessageEntry.ets',['buildMessageEntry']);
const users={displayName:()=>''};
for(const [input,expected,count] of [[deepInput,'leaf',50000],[blockInput,'last',0],[spoiler,'before 👨‍👩‍👧‍👦 tail',3]]){
  const row=ctx.buildMessageEntry({id:55,chat_id:7,content:input},users,false);
  assert.equal(row.contentType,'richMessage');assert.equal(row.text,expected);assert.equal(row.textEntities.length,count);assert.equal(row.richBlocks,input.message.blocks);
  if(input===spoiler)assert.deepEqual(Array.from(row.inlineCustomEmojiIds),['9007199254740993123']);
}
const mathMsg=message([
  para({'@type':'richTexts',texts:[text('inline '),{'@type':'richTextMathematicalExpression',expression:'a^2+b^2=c^2'}]}),
  {'@type':'pageBlockMathematicalExpression',expression:'d = (0.12260 \\pm 0.00023)'},
  {'@type':'pageBlockSubtitle',subtitle:text('Sub')},
  {'@type':'pageBlockFooter',footer:text('Foot')},
  {'@type':'pageBlockAuthorDate',author:text('Author')},
  {'@type':'pageBlockChatLink',title:'Channel'}
]);
const mathFlat=ctx.flattenRichMessage(mathMsg);
assert.equal(mathFlat.text,'inline a^2+b^2=c^2\nd = (0.12260 \\pm 0.00023)\nSub\nFoot\nAuthor\nChannel');
console.log('PASS: 3000 legacy preview/entity differential fixtures, table/caption/alias order, custom emoji UTF16/spoilers, DAG/cycle handling, 50000-deep rich and 10000-deep blocks through actual formatMsgContent + buildMessageEntry without recursive walking or comparison sort.');
