// Paste into the console on parliament.tas.gov.au, then run exportTasCurrentMembers() or exportTasMembers("a").
(() => {
  async function exportBatch({ indexPath, profilePath, indexType, profileType, offset, limit, historical }) {
    if (location.hostname !== "www.parliament.tas.gov.au") {
      throw new Error("Open parliament.tas.gov.au first");
    }
    if (!Number.isInteger(offset) || offset < 0 || !Number.isInteger(limit) || limit < 1) {
      throw new Error("offset must be non-negative and limit must be positive");
    }

    const indexUrl = `${location.origin}${indexPath}`;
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
      records.push({ type: indexType, url: indexUrl, html });
      const links = [...new Set([...index.querySelectorAll(`main a[href*="${profilePath}"]`)]
        .filter(link => !historical || link.textContent.includes(","))
        .map(link => new URL(link.getAttribute("href"), indexUrl).href))];
      if (!links.length) throw new Error(`${indexUrl}: no member links`);
      const batch = links.slice(offset, offset + limit);
      for (const url of batch) {
        const profileUrl = new URL(url);
        if (profileUrl.origin !== location.origin || !profileUrl.pathname.startsWith(profilePath)) {
          throw new Error(`Unexpected profile URL: ${url}`);
        }
        const body = await (await get(url)).text();
        const doc = new DOMParser().parseFromString(body, "text/html");
        const main = doc.querySelector("main");
        if (!main || (historical ? !main.textContent.includes("Given Names:") : !main.querySelector("h1"))) {
          throw new Error(`${url}: missing profile fields`);
        }
        const images = [...main.querySelectorAll("img")];
        const record = { type: profileType, url, html: body, photo: null, photo_pending: images.length > 0 };
        records.push(record);
        if (!historical && images.length !== 1) {
          record.photo_pending = true;
          throw new Error(`${url}: expected one portrait, found ${images.length}`);
        }
        if (images.length) {
          const imageUrl = new URL(images[0].getAttribute("src"), url);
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
        console.log(`Fetched ${records.length - 1}/${batch.length} profiles`);
      }
      console.log(`Next offset: ${offset + batch.length}; ${links.length} profiles in index`);
    } finally {
      if (records.length) {
        const download = document.createElement("a");
        const blob = new Blob(records.map(record => `${JSON.stringify(record)}\n`), { type: "application/x-ndjson" });
        download.href = URL.createObjectURL(blob);
        download.download = `tas-${indexType}-${Date.now()}.jsonl`;
        download.click();
        setTimeout(() => URL.revokeObjectURL(download.href), 10000);
        console.log(`Saved ${records.length} records, including any completed before an error`);
        const completed = records.filter(record => record.type === profileType && !record.photo_pending).length;
        console.log(`Resume at offset ${offset + completed}`);
      }
    }
  }

  window.exportTasMembers = (letter, { offset = 0, limit = 3 } = {}) => {
    if (!/^[a-z]$/.test(letter)) throw new Error("Supply a lowercase letter from a to z");
    return exportBatch({
      indexPath: `/visit-and-learn/historyindex/members/${letter}`,
      profilePath: "/visit-and-learn/historyindex/members/",
      indexType: "index", profileType: "profile", historical: true, offset, limit
    });
  };

  window.exportTasCurrentMembers = ({ offset = 0, limit = 3 } = {}) => exportBatch({
    indexPath: "/house-of-assembly/currentmembers",
    profilePath: "/house-of-assembly/currentmembers/",
    indexType: "current-index", profileType: "current-profile", historical: false, offset, limit
  });
})();
