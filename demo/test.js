const E=require('./engine.js');const st={bookings:[],blocks:[]};const d='2026-12-17';const ok=(n,c)=>console.log((c?'OK  ':'FAIL')+' '+n);
const hip=E.SUELTAS[0];
E.book(st,{client:'a',date:d,offer:hip,start:600});
ok('hiper ocupada 10:00',E.check(st,d,hip.steps,600));ok('hiper libre 11:10',!E.check(st,d,hip.steps,670));
ok('hiper 12:00 cruza el corte de 13',E.check(st,d,hip.steps,720)==='fuera de horario');
ok('hiper 15:00 ok',!E.check(st,d,hip.steps,900));
const con=E.SUELTAS[5];for(let i=0;i<3;i++)E.book(st,{client:'c'+i,date:d,offer:con,start:900});
ok('crio llena con 3 contraste',E.check(st,d,E.SUELTAS[4].steps,910)==='Crio completo');
ok('sab 9:00 cerrado',E.check(st,'2026-12-19',hip.steps,540)==='fuera de horario');ok('sab 10:00 ok',!E.check(st,'2026-12-19',hip.steps,600));
ok('sab 19:00 hiper no entra',E.check(st,'2026-12-19',hip.steps,1140));
st.blocks.push({date:'2026-12-18',res:'all',allDay:true,start:0,end:1440});
ok('feriado cierra el día',E.slots(st,'2026-12-18',hip.steps).length===0);
ok('ningún slot entre 13 y 15',E.slots(st,'2026-12-21',E.SUELTAS[4].steps).every(t=>t<780-10+1&&t+10<=780||t>=900));
for(let i=0;i<3;i++)E.book(st,{client:'z',date:'2026-12-21',offer:E.SUELTAS[4],start:480+i*30,plan:true});
try{E.book(st,{client:'z',date:'2026-12-23',offer:E.SUELTAS[4],start:600,plan:true});ok('límite semanal',0)}catch(e){ok('límite semanal',1)}
