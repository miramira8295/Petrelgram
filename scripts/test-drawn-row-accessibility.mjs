import assert from 'node:assert/strict';
import {ctx,load,compiled,ui,data,style,group} from './test-drawn-text-row.mjs';
load(compiled+'pages/chat/DrawnRowAccessibility.ts',['DrawnRowAccessibility']);
const message=group('visible secret link',[{offset:8,length:6,type:{'@type':'textEntityTypeSpoiler'}},{offset:15,length:4,type:{'@type':'textEntityTypeTextUrl',url:'https://visible.test'}}]);
Object.assign(message.head,{senderName:'Sender',isOutgoing:true});
const plan=new ctx.DrawnTextLayouts().prepare(ui,message,data,style);
const view=Object.assign(Object.create(ctx.DrawnRowAccessibility.prototype),{plan,msg:message.head,sendState:'sending'});
view.plan={...plan,avatar:{x:0,y:0,width:38,height:38}};
view.msg={...message.head,senderId:-100,senderIsUser:false,senderName:'Anonymous group'};
assert.ok(view.targets.some(t=>t.key==='avatar' && t.label==='Anonymous group'));
view.msg={...view.msg,senderId:0};assert.ok(!view.targets.some(t=>t.key==='avatar'));
view.plan=plan;view.msg=message.head;
const targets=view.targets;
assert.ok(targets[0].label.includes('a11y_message_sending'));
assert.ok(!targets[0].label.includes('secret'),'spoken body must not reveal concealed text');
assert.ok(targets.some(t=>t.label==='link'));
assert.ok(targets.some(t=>t.label==='mb_spoiler'));
const calls=[];view.onActivate=(...a)=>calls.push(a);view.onMenu=()=>calls.push('menu');
Object.defineProperty(view,'targets',{value:targets,configurable:true});
view.activate(targets[0],{});assert.equal(calls[0],'menu');
const link=targets.find(t=>t.label==='link');view.activate(link,{});assert.equal(calls.length,2);
assert.equal(calls[1][0],link.x+link.width/2);
Object.defineProperty(view,'targets',{value:[],configurable:true});view.activate(link,{});assert.equal(calls.length,2,'stale semantic target cannot act after recycling');
assert.equal(ctx.drawnTextRowEligible(message,data,false,true),true);
// Wrapped multiline link keeps continuation hit rects clickable (with accessible:false so screen readers don't duplicate)
// and physical touch clicks on the bubble body route by tap coordinates instead of forcing openMenu.
const wrappedLink={url:'https://wrapped.test',accessibilityLabel:'https://wrapped.test',hidesUrl:false,start:0,end:20,label:'https://wrapped.test',accessibilityFirst:true};
const wrappedHits=[
  {key:'w0',link:wrappedLink,x:10,y:40,widthVp:120,heightVp:20,accessible:true},
  {key:'w1',link:wrappedLink,x:10,y:60,widthVp:80,heightVp:20,accessible:false}
];
const HitIndex=plan.caption.hitIndex.constructor;
const wrappedPlan={...plan,caption:{...plan.caption,hits:wrappedHits,hitIndex:new HitIndex(wrappedHits)}};
const wrappedView=Object.assign(Object.create(ctx.DrawnRowAccessibility.prototype),{plan:wrappedPlan,msg:message.head,sendState:'sent'});
const wrappedTargets=wrappedView.targets;
const line1=wrappedTargets.find(t=>t.key==='text:w0');
const line2=wrappedTargets.find(t=>t.key==='text:w1');
assert.ok(line1 && line1.accessible===true,'first line remains spoken');
assert.ok(line2 && line2.accessible===false,'continuation line stays clickable without duplicate speech');
const wCalls=[];wrappedView.onActivate=(...a)=>wCalls.push(['activate',...a]);wrappedView.onMenu=()=>wCalls.push(['menu']);
Object.defineProperty(wrappedView,'targets',{value:wrappedTargets,configurable:true});
wrappedView.activate(line2,{source:ctx.SourceType.TouchScreen,x:10,y:10});
assert.equal(wCalls.length,1);assert.equal(wCalls[0][0],'activate');assert.equal(wCalls[0][1],line2.x+line2.width/2);assert.equal(wCalls[0][2],line2.y+line2.height/2);
const body=wrappedTargets[0];
wrappedView.activate(body,{source:ctx.SourceType.TouchScreen,x:20,y:84});
assert.equal(wCalls.length,2);assert.equal(wCalls[1][0],'activate','physical touch near link delegates to coordinate hit-test');
assert.equal(wCalls[1][1],body.x+20);assert.equal(wCalls[1][2],body.y+84);
wrappedView.activate(body,{});
assert.equal(wCalls.length,3);assert.equal(wCalls[2][0],'menu','non-touch screen-reader body activation still opens menu');
// Physical semantic activation near a link inside DrawnMessageRow honors link touch slop instead of opening menu.
const openedLinks=[]; let menuOpened=0;
const rowHost=Object.assign(Object.create(ctx.DrawnMessageRow.prototype),{
  env:{gestureScheme:'tapFirst'},
  claimed:false,touchRowId:0,touchChatId:0,touchPlan:null,touchX:0,touchY:0,touchLink:null,touchStartedOnLink:false,
  foreground:{press(){}},openMenu:()=>{menuOpened++;},openDocumentLink:()=>false
});
Object.defineProperties(rowHost,{
  plan:{value:wrappedPlan,configurable:true},
  rowGroup:{value:message,configurable:true},
  rowData:{value:{chatId:1,selectionActive:false},configurable:true},
  actions:{value:{onLinkTap:(url)=>openedLinks.push(url)},configurable:true}
});
rowHost.click({source:ctx.SourceType.TouchScreen},wrappedPlan.captionX+20,wrappedPlan.captionY+85,true);
assert.deepEqual(openedLinks,['https://wrapped.test'],'physical touch within 8vp below wrapped link opens link');
assert.equal(menuOpened,0,'must not pop up bubble menu when tapping within link slop');
console.log('PASS: same-row semantic descendants, concealed content, send status, distinct link/reveal actions, wrapped continuation lines, physical touch slop and stale-target isolation.');
