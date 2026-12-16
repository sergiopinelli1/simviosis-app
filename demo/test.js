const E=require('./engine.js');const st={bookings:[],blocks:[]};const d='2026-12-17';
const hip=E.SUELTAS[0];
E.book(st,{client:'a',date:d,offer:hip,start:600});
console.log('hiper 10:00 again ->',E.check(st,d,hip.steps,600),'| 11:10 ->',E.check(st,d,hip.steps,670),'| 10:30 ->',E.check(st,d,hip.steps,630));
const lon1=E.CIRCUITOS.longevidad.blocks[0]; // luz24+hiper70+sauna20 starting 9:36 => hiper 10:00
console.log('lon1 9:36 ->',E.check(st,d,lon1.steps,576),'| lon1 8:46 (hiper 9:10-10:20) ->',E.check(st,d,lon1.steps,526),'| 8:26 (hiper 8:50-10:00) ->',E.check(st,d,lon1.steps,506));
const con=E.SUELTAS[5];for(let i=0;i<3;i++)E.book(st,{client:'c'+i,date:d,offer:con,start:900});
console.log('crio 15:10 with 3 contraste ->',E.check(st,d,E.SUELTAS[4].steps,910),'| sauna ->',E.check(st,d,E.SUELTAS[2].steps,910),'| crio 15:30 ->',E.check(st,d,E.SUELTAS[4].steps,930));
st.blocks.push({date:d,res:'luz',start:720,end:780});
console.log('luz 12:10 blocked ->',E.check(st,d,E.SUELTAS[1].steps,730));
console.log('sat 17:50 hiper ->',E.check(st,'2026-12-19',hip.steps,1070),'sun ->',E.check(st,'2026-12-20',hip.steps,600));
for(let i=0;i<3;i++)E.book(st,{client:'z',date:'2026-12-21',offer:lon1,start:480+i*200,plan:true});
try{E.book(st,{client:'z',date:'2026-12-23',offer:lon1,start:600,plan:true})}catch(e){console.log('4th ->',e.message)}
