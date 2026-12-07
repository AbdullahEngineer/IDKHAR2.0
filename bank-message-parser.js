/* MASAR C.2 — local parsing only; no storage or network requests. */
(function(root){
'use strict';
const normalize = s => s.normalize('NFKC').replace(/[٠-٩]/g,c=>String('٠١٢٣٤٥٦٧٨٩'.indexOf(c))).replace(/[۰-۹]/g,c=>String('۰۱۲۳۴۵۶۷۸۹'.indexOf(c))).replace(/\u066b/g,'.').replace(/\u066c/g,',').replace(/[\u200e\u200f\u061c]/g,'').replace(/\s+/g,' ').trim();
function classify(merchant){
 const s=normalize(merchant||'');
 if(/ساسكو|sasco|أرامكو|ارامكو|aramco|أدريس|ادريس|aldrees|الدريس|محطة وقود/i.test(s)) return 'بنزين';
 if(/الكهرباء|electricity|stc|موبايلي|mobily|زين السعودية/i.test(s)) return 'فواتير';
 if(/بنده|بندة|panda|carrefour|كارفور|lulu|لولو/i.test(s)) return 'تسوق';
 return 'أخرى';
}
async function parse(raw){
 if(typeof raw!=='string'||!raw.trim()||raw.length>4000) throw Error('أدخل رسالة واحدة صالحة');
 const s=normalize(raw);
 if(/\botp\b|verification code|one.time password|رمز|كود التحقق|كلمة المرور/i.test(s)) throw Error('رسائل التحقق غير مقبولة');
 if(/تحويل|حوالة|transfer|refund|استرداد|عكس العملية/i.test(s)) throw Error('التحويلات والاستردادات تحتاج مراجعة يدوية');
 if(/USD|EUR|AED|KWD|دولار|درهم|دينار|\$/i.test(s)) throw Error('الريال السعودي فقط مدعوم حاليا');
 const income=/إيداع|ايداع|deposit|credited|راتب/i.test(s), expense=/شراء|سحب|خصم|purchase|withdrawal|debited|مدى/i.test(s);
 if(income===expense) throw Error('نوع العملية غير واضح');
 const n='(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\\.[0-9]{1,2})?';
 const cur='(?:SAR|ر\\.\\s?س\\.?|ريال(?: سعودي)?)';
 const re=new RegExp('(?:مبلغ|بمبلغ|amount)\\s*[:：]?\\s*(?:'+cur+'\\s*)?('+n+')(?![0-9.,])(?:\\s*'+cur+')?|'+cur+'\\s*('+n+')(?![0-9.,])|('+n+')(?![0-9.,])\\s*'+cur,'gi');
 const matches=[...s.matchAll(re)];
 if(matches.length!==1) throw Error('المبلغ غير واضح أو توجد مبالغ متعددة');
 const amount=Number((matches[0][1]||matches[0][2]||matches[0][3]).replace(/,/g,''));
 if(!Number.isFinite(amount)||amount<=0||amount>999999999999) throw Error('المبلغ غير صالح');
 const merchantMatch=raw.match(/(?:لدى|التاجر|merchant|at)\s*[:：]?\s*([^\n\r;،]+?)(?=\s+(?:في|بتاريخ|الرصيد|balance|date|وقت)\s|[\n\r;،]|$)/i);
 const merchant=merchantMatch?normalize(merchantMatch[1]).slice(0,200):null;
 const bank_name=/الراجحي|al\s?rajhi/i.test(s)?'الراجحي':/الأهلي|الاهلي|\bSNB\b/i.test(s)?'الأهلي':null;
 const account=s.match(/(?:بطاقة|حساب|card|account)\s*[:：]?\s*[*xX•-]*\s*(\d{4})(?!\d)/i);
 const date=s.match(/\b(20\d{2})-(\d{2})-(\d{2})\b(?:[ T](\d{2}):(\d{2}))?/);
 let occurred_at=null;
 if(date){const [_,y,m,d,h='00',min='00']=date; const iso=`${y}-${m}-${d}T${h}:${min}:00+03:00`; const check=new Date(`${y}-${m}-${d}T00:00:00Z`); if(!Number.isNaN(+check)&&check.toISOString().slice(0,10)===`${y}-${m}-${d}`&&+h<24&&+min<60) occurred_at=new Date(iso).toISOString();}
 const hash=await globalThis.crypto.subtle.digest('SHA-256',new TextEncoder().encode(s));
 const fingerprint=Array.from(new Uint8Array(hash),b=>b.toString(16).padStart(2,'0')).join('');
 return {fingerprint,bank_name,direction:income?'income':'expense',amount,currency:'ر.س',merchant,category:income?'أخرى':classify(merchant),occurred_at,account_last4:account?account[1]:null};
}
const api=Object.freeze({parse,classify});
if(typeof module==='object'&&module.exports) module.exports=api; else root.MasarBankParser=api;
})(globalThis);
