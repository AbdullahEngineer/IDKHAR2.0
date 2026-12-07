const assert=require('node:assert/strict');
const p=require('../assets/js/bank-message-parser.js');
(async()=>{
 const a=await p.parse('شراء بمبلغ ١٢٥٫٥٠ SAR\nلدى ساسكو\nبطاقة **1234\n2026-12-07 10:30');
 assert.equal(a.amount,125.5);assert.equal(a.category,'بنزين');assert.equal(a.direction,'expense');assert.equal(a.account_last4,'1234');assert.equal(a.occurred_at,'2026-12-07T07:30:00.000Z');
 assert.equal((await p.parse('إيداع مبلغ 5000 ريال')).direction,'income');
 assert.equal((await p.parse('شراء SAR 50\nلدى شركة الكهرباء')).category,'فواتير');
 assert.equal((await p.parse('شراء SAR 50')).occurred_at,null);
 assert.equal((await p.parse('شراء SAR 50')).fingerprint,(await p.parse(' شراء  SAR 50 ')).fingerprint);
 for(const s of ['OTP 1234 شراء SAR 50','تحويل SAR 50','شراء USD 50','شراء SAR 50 الرصيد SAR 100','شراء SAR 0','رسالة عادية','شراء SAR 12.345']) await assert.rejects(()=>p.parse(s));
 console.log('PASS: parser assertions');
})().catch(e=>{console.error(e);process.exitCode=1;});
