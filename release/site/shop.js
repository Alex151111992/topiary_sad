(() => {
  const q = s => document.querySelector(s);
  const money = n => n.toLocaleString('ru-RU',{maximumFractionDigits:2})+' ₽';
  const account=q('#account'), shop=q('#shop'), form=q('#dimensions');
  const cartKey='topiary.cart.v1';
  let cart=[], chosen='', fromCart=false, quote, version=0;
  try {
    const saved=JSON.parse(localStorage.getItem(cartKey));
    if(Array.isArray(saved)) cart=saved.filter(x=>x && typeof x.name==='string' && Number.isFinite(x.price) && x.price>=0).slice(0,30);
  } catch {}
  for(const d of [shop,account]) d.querySelector('.dismiss').onclick=()=>d.close();
  q('#login-nav').onclick=()=>account.showModal();
  if(location.hash==='#login'||returnMessage) account.showModal();
  document.addEventListener('keydown',e=>{if(e.key==='Escape') closeGalleryModal()});
  q('.nav-menu').onclick=()=>{
    q('.nav-menu').classList.remove('mobile-open');
    q('.burger').setAttribute('aria-expanded','false');
  };
  function openShop(basket){
    q('#calc').hidden=basket; q('#basket').hidden=!basket;
    if(!shop.open) shop.showModal();
  }
  q('#calc-open').onclick=()=>openShop(false);
  q('.cart-widget').onclick=()=>openShop(true);
  q('.cart-widget').onkeydown=e=>{
    if(['Enter',' '].includes(e.key)){e.preventDefault();openShop(true)}
  };
  const line=x=>x.name+' — '+money(x.price);
  const total=()=>cart.reduce((sum,x)=>sum+x.price,0);
  function render(){
    q('.cart-count').textContent=cart.length;
    q('.cart-total').textContent=money(total());
    q('#items').replaceChildren();
    cart.forEach((item,index)=>{
      const row=document.createElement('div'), remove=document.createElement('button');
      row.textContent=line(item);remove.textContent='Убрать';
      remove.onclick=()=>{cart.splice(index,1);change()};
      row.append(remove);q('#items').append(row);
    });
    q('#total').textContent=cart.length?'Предварительно '+money(total()):'В корзине пока нет изделий';
    q('#checkout').disabled=!cart.length;
    try{localStorage.setItem(cartKey,JSON.stringify(cart))}catch{}
  }
  function change(){if(fromCart)select('',false);render()}
  window.requestProduct=({name,price})=>select('Под заказ — '+name+' · предварительно '+money(price),false);
  window.addProduct=({name,price})=>{
    if(cart.length>=30){alert('В одной заявке до 30 изделий.');return}
    cart.push({name,price});change();openShop(true);
  };
  function select(text,basket){
    chosen=text;fromCart=basket;
    q('#selection').hidden=!text;q('#selection pre').textContent=text;
    q('#callback-status').textContent='';
    if(text){
      shop.close();q('#name').focus({preventScroll:true});
      q('#contacts').scrollIntoView({block:'start'});
    }
  }
  q('#selection button').onclick=()=>select('',false);
  q('#checkout').onclick=()=>select(cart.map(line).join('\n')+'\nПредварительно '+money(total()),true);
  window.orderText=()=>chosen;
  window.confirmOrder=()=>{
    if(fromCart)cart=[];
    fromCart=false;chosen='';q('#selection').hidden=true;render();
  };
  form.oninput=()=>{version++;quote=null;q('output').textContent='';q('#options').hidden=true};
  form.onsubmit=async e=>{
    e.preventDefault();form.oninput();
    const turn=version;
    const params=new URLSearchParams(new FormData(form));
    q('output').textContent='Считаем…';
    try {
      const r=await fetch('calculate.php?'+params,{signal:AbortSignal.timeout(8000)});
      const data=await r.json();
      if(turn!==version)return;
      if(!r.ok||!Number.isFinite(data.price))throw Error();
      quote={name:'По размерам '+[...params.values()].join(' × ')+' см',price:data.price};
      q('output').textContent='Предварительно '+money(data.price);
      q('#options').hidden=false;
    } catch {if(turn===version)q('output').textContent='Проверьте размеры и попробуйте ещё раз.'}
  };
  q('#add').onclick=()=>window.addProduct(quote);
  q('#request').onclick=()=>select(line(quote),false);
  render();
})();
