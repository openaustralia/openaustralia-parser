// Paste this file into the console on parliament.tas.gov.au, then run exportTasMembers("a").
window.exportTasMembers = async function (letter, { offset = 0, limit = 3 } = {}) {
  if (!/^[a-z]$/.test(letter) || location.hostname !== "www.parliament.tas.gov.au") {
    throw new Error("Open parliament.tas.gov.au and supply a lowercase letter from a to z");
  }
  if (!Number.isInteger(offset) || offset < 0 || !Number.isInteger(limit) || limit < 1) {
    throw new Error("offset must be non-negative and limit must be positive");
  }

  const indexUrl = `${location.origin}/visit-and-learn/historyindex/members/${letter}`;
  const records = [];
  const pause = () => new Promise(resolve => setTimeout(resolve, 1200));
  const get = async url => {
    await pause();
    const response = await fetch(url);
    if (!response.ok) throw new Error(`${url}: HTTP ${response.status}`);
    return response;
  };
  try {
    const html = await (await get(indexUrl)).text();
    const index = new DOMParser().parseFromString(html, "text/html");
    if (!index.querySelector("main")) throw new Error(`${indexUrl}: missing index`);
    records.push({ type: "index", url: indexUrl, html });
    const links = [...index.querySelectorAll('main a[href*="/historyindex/members/"]')]
      .filter(link => link.textContent.includes(","))
      .map(link => new URL(link.getAttribute("href"), indexUrl).href);
    const batch = [...new Set(links)].slice(offset, offset + limit);
    for (const url of batch) {
      if (new URL(url).origin !== location.origin) throw new Error(`Unexpected biography URL: ${url}`);
      const body = await (await get(url)).text();
      const doc = new DOMParser().parseFromString(body, "text/html");
      const main = doc.querySelector("main");
      if (!main || !main.textContent.includes("Given Names:")) throw new Error(`${url}: missing biography fields`);
      const image = main.querySelector("img");
      const record = { type: "profile", url, html: body, photo: null, photo_pending: !!image };
      records.push(record);
      if (image) {
        const imageUrl = new URL(image.getAttribute("src"), url);
        if (imageUrl.origin !== location.origin || !imageUrl.pathname.startsWith("/__data/assets/image/")) {
          throw new Error(`Unexpected image URL: ${imageUrl}`);
        }
        const blob = await (await get(imageUrl.href)).blob();
        if (!blob.type.startsWith("image/")) throw new Error(`${imageUrl}: not an image`);
        const data = await new Promise((resolve, reject) => {
          const reader = new FileReader();
          reader.onload = () => resolve(reader.result);
          reader.onerror = () => reject(reader.error);
          reader.readAsDataURL(blob);
        });
        record.photo = { url: imageUrl.href, data };
        record.photo_pending = false;
      }
      console.log(`${letter}: fetched ${records.length - 1}/${batch.length} biographies`);
    }
    console.log(`Next offset: ${offset + batch.length}; ${links.length} biographies in index`);
  } finally {
    if (records.length) {
      const download = document.createElement("a");
      const blob = new Blob(records.map(record => `${JSON.stringify(record)}\n`), { type: "application/x-ndjson" });
      download.href = URL.createObjectURL(blob);
      download.download = `tas-${letter}-${Date.now()}.jsonl`;
      download.click();
      setTimeout(() => URL.revokeObjectURL(download.href), 10000);
      console.log(`Saved ${records.length} records, including any completed before an error`);
      const completed = records.filter(record => record.type === "profile" && !record.photo_pending).length;
      console.log(`Resume at offset ${offset + completed}`);
    }
  }
};
