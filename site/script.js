// The shared server catalogue replaces the old per-browser localStorage editor.
function showProduct(product,price) {
  const view=document.querySelector('#product-view');
  const main=view.querySelector('#product-photo'), thumbs=view.querySelector('#product-thumbs');
  const placeholder='/assets/catalog-placeholder.svg';
  const photos=[product.img,...(product.gallery||[])].filter(url=>url && url!==placeholder);
  if(!photos.length) photos.push(placeholder);
  let current=0;
  function show(i) {
    current=(i+photos.length)%photos.length;
    main.alt=product.name+' — фото '+(current+1);
    main.onerror=()=>{main.onerror=null;main.src=placeholder};
    main.src=photos[current];
    Array.from(thumbs.children).forEach((btn,j)=>btn.setAttribute('aria-pressed',String(j===current)));
  }
  thumbs.replaceChildren();
  if(photos.length>1) photos.forEach((url,i)=>{
    const btn=document.createElement('button'), thumb=new Image();
    btn.type='button'; btn.setAttribute('aria-label','Показать фото '+(i+1));
    thumb.src=url; thumb.alt=''; btn.append(thumb); btn.onclick=()=>show(i); thumbs.append(btn);
  });
  view.onkeydown=e=>{
    if(e.key==='ArrowLeft'||e.key==='ArrowRight'){
      e.preventDefault(); show(current+(e.key==='ArrowLeft'?-1:1));
    }
  };
  show(0);
  view.querySelector('small').textContent=product.category;
  view.querySelector('h2').textContent=product.name;
  view.querySelector('p').textContent=product.desc;
  view.querySelector('strong').textContent=price;
  view.querySelector('.dismiss').onclick=()=>view.close();
  view.querySelector('.btn').onclick=()=>{view.close();window.addProduct(product)};
  view.showModal(); view.scrollTop=0;
}

function productCard(product) {
  const card = document.createElement('article');
  card.className = 'product-card';
  const image = document.createElement('img');
  image.src = product.img;
  image.alt = product.name;
  image.loading = 'lazy';
  image.addEventListener('error', () => { image.src = '/assets/catalog-placeholder.svg'; }, { once: true });
  const name = document.createElement('h3'); name.textContent = product.name;
  const description = document.createElement('p'); description.textContent = product.desc;
  const price = document.createElement('div'); price.className = 'price';
  price.textContent = new Intl.NumberFormat('ru-RU', { style: 'currency', currency: 'RUB', maximumFractionDigits: 2 }).format(product.price);
  const buy=document.createElement('button');
  buy.type='button'; buy.textContent='В корзину';
  buy.onclick=()=>window.addProduct(product);
  image.decoding='async';
  const details=document.createElement('button');
  details.type='button'; details.className='open-product'; details.textContent='Подробнее';
  details.setAttribute('aria-label','Подробнее о товаре '+product.name);
  card.onclick=e=>{ if(!buy.contains(e.target)) showProduct(product,price.textContent); };
  if((!product.img || product.img.endsWith('catalog-placeholder.svg')) && product.gallery?.length) image.src=product.gallery[0];
  const actions=document.createElement('div'); actions.className='card-actions'; actions.append(details,buy);
  card.append(image, name, description, price, actions);
  return card;
}

async function refreshCatalog() {
  const grid = document.querySelector('#catalog-grid');
  if (!grid) return;
  try {
    const response = await fetch('/api/catalog', { cache: 'no-store', credentials: 'same-origin', signal: AbortSignal.timeout(10000) });
    if (!response.ok) throw new Error();
    const result = await response.json();
    if (!Array.isArray(result.products)) throw new Error();
    grid.replaceChildren(...result.products.map(productCard));
    if (!result.products.length) {
      const empty = document.createElement('p'); empty.textContent = 'В каталоге пока нет опубликованных изделий.'; grid.append(empty);
    }
  } catch {
    const message = document.createElement('p'); message.textContent = 'Не удалось загрузить каталог. ';
    const retry = document.createElement('button'); retry.type = 'button'; retry.textContent = 'Попробовать снова';
    retry.addEventListener('click', refreshCatalog); grid.replaceChildren(message, retry);
  }
}

document.addEventListener('DOMContentLoaded', () => {
  refreshCatalog();
  const burger = document.querySelector('.burger');
  burger?.addEventListener('click', () => {
    const nav = document.querySelector('header nav');
    const open = nav.classList.toggle('mobile-open');
    burger.setAttribute('aria-expanded', String(open));
  });
});
window.addEventListener('pageshow', event => { if (event.persisted) refreshCatalog(); });
