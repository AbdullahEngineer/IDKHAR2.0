/* MASAR C.2 — bank SMS parser.
   Parses only text explicitly shared/pasted by the user. It cannot read the phone SMS inbox. */
(function(root){
'use strict';

const normalize = value => String(value || '')
  .normalize('NFKC')
  .replace(/[٠-٩]/g, c => String('٠١٢٣٤٥٦٧٨٩'.indexOf(c)))
  .replace(/[۰-۹]/g, c => String('۰۱۲۳۴۵۶۷۸۹'.indexOf(c)))
  .replace(/\u066b/g,'.').replace(/\u066c/g,',')
  .replace(/[\u200e\u200f\u061c]/g,'')
  .replace(/[ \t]+/g,' ')
  .replace(/\r/g,'')
  .trim();

function detectBank(text){
  const patterns = [
    [/مصرف الراجحي|بنك الراجحي|الراجحي|al\s?rajhi/i,'مصرف الراجحي'],
    [/البنك الأهلي السعودي|الأهلي السعودي|الاهلي السعودي|\bSNB\b|snb\s?bank/i,'البنك الأهلي السعودي'],
    [/بنك الرياض|riyad\s?bank/i,'بنك الرياض'],
    [/بنك الإنماء|مصرف الإنماء|الانماء|alinma/i,'مصرف الإنماء'],
    [/بنك البلاد|bank albilad|albilad/i,'بنك البلاد'],
    [/البنك السعودي الفرنسي|السعودي الفرنسي|bsf/i,'البنك السعودي الفرنسي'],
    [/بنك الجزيرة|bank aljazira|aljazira/i,'بنك الجزيرة'],
    [/ساب|sabb|saab/i,'ساب'],
    [/stc\s?bank/i,'stc bank'],
    [/urpay/i,'urpay']
  ];
  return (patterns.find(([re])=>re.test(text))||[])[1] || null;
}

function detectCategory(merchant, text){
  const s = normalize((merchant||'')+' '+(text||'')).toLowerCase();
  if(/ساسكو|sasco|أرامكو|ارامكو|aramco|الدريس|ادريس|aldrees|وقود|fuel|petrol|gas station/.test(s)) return {category:'بنزين',label:'وقود'};
  if(/الكهرباء|electricity|stc|موبايلي|mobily|زين السعودية|zain|فاتورة|bill/.test(s)) return {category:'فواتير',label:'فواتير واتصالات'};
  if(/بنده|بندة|panda|carrefour|كارفور|lulu|لولو|tamimi|التميمي|دانوب|الدّانوب/.test(s)) return {category:'تسوق',label:'مقاضي وتسوق'};
  if(/restaurant|restauran|مطعم|مطاعم|cafe|coffee|كافيه|مقهى|food|وجبات/.test(s)) return {category:'ترفيه',label:'مطاعم ومقاهي'};
  if(/amazon|noon|نون|جرير|jarir|ikea|ايكيا|shopping|متجر/.test(s)) return {category:'تسوق',label:'تسوق'};
  return {category:'أخرى',label:'أخرى'};
}

function parseDate(text){
  const iso = text.match(/\b(20\d{2})-(\d{1,2})-(\d{1,2})(?:[ T](\d{1,2}):(\d{2})(?::(\d{2}))?)?\b/);
  let y,m,d,h='00',min='00',sec='00';
  if(iso){ [,y,m,d,h='00',min='00',sec='00']=iso; }
  else {
    // Saudi SMS convention: DD/MM/YY. Example: 6/12/26 = 6 December 2026.
    const ymd = /حوالة|تحويل/.test(text) && text.match(/(?:^|\D)(\d{2})\/(\d{1,2})\/(\d{1,2})(?:\s+(\d{1,2}):(\d{2}))?(?:\D|$)/);
    const dmy = ymd ? [ymd[0],ymd[3],ymd[2],ymd[1],ymd[4],ymd[5]] : text.match(/(?:^|\D)(\d{1,2})\/(\d{1,2})\/(\d{2}|\d{4})(?:\s+(\d{1,2}):(\d{2}))?(?:\D|$)/);
    if(!dmy) return null;
    let day=Number(dmy[1]), month=Number(dmy[2]), year=Number(dmy[3]);
    if(year<100) year += year>=70 ? 1900 : 2000;
    y=String(year); m=String(month); d=String(day); h=dmy[4]||'00'; min=dmy[5]||'00';
  }
  const yy=Number(y), mm=Number(m), dd=Number(d), hh=Number(h), mi=Number(min), ss=Number(sec);
  const check=new Date(Date.UTC(yy,mm-1,dd));
  if(check.getUTCFullYear()!==yy||check.getUTCMonth()!==mm-1||check.getUTCDate()!==dd||hh>23||mi>59||ss>59) return null;
  // Saudi Arabia UTC+3. Store a timestamp with an explicit offset.
  return new Date(`${String(yy).padStart(4,'0')}-${String(mm).padStart(2,'0')}-${String(dd).padStart(2,'0')}T${String(hh).padStart(2,'0')}:${String(mi).padStart(2,'0')}:${String(ss).padStart(2,'0')}+03:00`).toISOString();
}

async function fingerprint(text){
  const normalized=normalize(text).toLowerCase().replace(/[،؛]/g,' ').replace(/\s+/g,' ').trim();
  if(root.crypto && root.crypto.subtle && root.TextEncoder){
    const hash=await root.crypto.subtle.digest('SHA-256',new TextEncoder().encode(normalized));
    return Array.from(new Uint8Array(hash),b=>b.toString(16).padStart(2,'0')).join('');
  }
  // Fallback for local testing only; production HTTPS supports SHA-256 above.
  let h=2166136261;
  for(let i=0;i<normalized.length;i++){h^=normalized.charCodeAt(i);h=Math.imul(h,16777619);}
  throw Error('يتطلب التحليل اتصال HTTPS آمنًا');
}

async function parse(raw){
  if(typeof raw!=='string'||!raw.trim()||raw.length>4000) throw Error('أدخل رسالة واحدة صالحة');
  const s=normalize(raw);
  if(/\botp\b|verification code|one.time password|رمز التحقق|كود التحقق|كلمة المرور/.test(s.toLowerCase())) throw Error('رسائل التحقق ورموز OTP غير مقبولة');

  const isRefund=/استرداد|مردود|refund|reversal|عكس العملية/i.test(s);
  const isTransferIn=/حوالة(?: داخلية| محلية| دولية)? واردة|تحويل وارد|تم استلام حوالة|received transfer|incoming transfer/i.test(s);
  const isTransferOut=/حوالة(?: داخلية| محلية| دولية)? صادرة|تحويل صادر|تم تحويل مبلغ إلى|sent transfer|outgoing transfer/i.test(s);
  const isATM=/سحب|withdrawal/i.test(s);
  const income=isTransferIn||isRefund||/إيداع|ايداع|deposit|credited|راتب/i.test(s);
  const expense=isTransferOut||isATM||/شراء|نقاط البيع|نقطة البيع|خصم|purchase|debited/i.test(s);
  if(income===expense) throw Error('نوع العملية غير واضح؛ راجع نص الرسالة');
  if(/USD|EUR|AED|KWD|دولار|درهم|دينار|\$/.test(s)) throw Error('الريال السعودي فقط مدعوم حاليًا');

  const n='(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\\.[0-9]{1,2})?';
  const cur='(?:SAR|SR|ر\\.\\s?س\\.?|ريال(?: سعودي)?)';
  const amountRe=new RegExp('(?:مبلغ|بمبلغ|amount)\\s*[:：]?\\s*(?:'+cur+'\\s*)?('+n+')(?![0-9.,])(?:\\s*'+cur+')?|'+cur+'\\s*('+n+')(?![0-9.,])|('+n+')(?![0-9.,])\\s*'+cur,'gi');
  const amounts=[...s.matchAll(amountRe)];
  if(amounts.length!==1) throw Error('المبلغ غير واضح أو توجد مبالغ متعددة');
  const amount=Number((amounts[0][1]||amounts[0][2]||amounts[0][3]).replace(/,/g,''));
  if(!Number.isFinite(amount)||amount<=0||amount>999999999999) throw Error('المبلغ غير صالح');

  const merchantLine=s.match(/(?:لدى|التاجر|merchant|\bat\b)\s*[:：]?\s*([^\n\r;،]+)/i);
  const party=isTransferIn?s.match(/^من\s*\d{4}\s*[;؛]\s*(.+)$/m):isTransferOut?s.match(/^ل[ـ]?\s*\d{4}\s*[;؛]\s*(.+)$/m):isATM?s.match(/^من\s*([^\n]+)$/m):null;
  const merchant=normalize((party||merchantLine||[])[1]||'').slice(0,200).replace(/\s+(?:مبلغ|amount)\s*[:：]?.*$/i,'').trim()||null;
  const bank_name=detectBank(s);
  const account=isTransferIn?s.match(/^ل[ـ]?\s*(\d{4})(?!\d)/m):isTransferOut?s.match(/^من\s*(\d{4})(?!\d)/m):s.match(/(?:بطاقة|حساب|card|account|عبر)\s*[:：]?\s*[*xX•-]*\s*(\d{4})(?!\d)/i);
  const payment_method=/ابل\s*باي|آبل\s*باي|apple\s*pay/i.test(s)?'Apple Pay':/فيزا|visa/i.test(s)?'Visa':/مدى|mada/i.test(s)?'مدى':null;
  const transaction_type=isTransferIn?'حوالة واردة':isTransferOut?'حوالة صادرة':isATM?'سحب صراف آلي':isRefund?'استرداد':income?'إيداع':/نقاط البيع|نقطة البيع|\bpos\b/i.test(s)?'نقاط بيع':'عملية بطاقة';
  const cat=detectCategory(merchant,s);
  const occurred_at=parseDate(s);
  const fp=await fingerprint(raw);
  return {
    fingerprint:fp,
    bank_name,
    direction:income?'income':'expense',
    amount,
    currency:'ر.س',
    merchant,
    counterparty:(isTransferIn||isTransferOut)?merchant:null,
    category:income?'أخرى':cat.category,
    occurred_at,
    account_last4:account?account[1]:null,
    payment_method,
    transaction_type,
    merchant_type:cat.label,
    date_was_parsed:!!occurred_at
  };
}

const api=Object.freeze({parse,detectCategory,parseDate});
if(typeof module==='object'&&module.exports) module.exports=api;
else root.MasarBankParser=api;
})(globalThis);
