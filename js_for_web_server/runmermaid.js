  import mermaid from "https://cdn.jsdelivr.net/npm/mermaid@12/dist/mermaid.esm.min.mjs";
  
  window.mermaid = marmaid;

  mermaid.initialize({ 
    startOnLoad: false,
    logLevel: 'error', // Silences non-critical warnings
    securityLevel: 'loose' // Vital if your content has any HTML tags or specific text markers
  });

  document.addEventListener("DOMContentLoaded", async () => {
    // Select elements that haven't been processed yet
    const elements = document.querySelectorAll('.mermaid');
    
    for (let i = 0; i < elements.length; i++) {
      const container = elements[i];
      
      // 1. Clean the inner text to remove hidden HTML encoding (e.g., &gt; instead of >)
      let code = container.innerText
        .replace(/&gt;/g, '>')
        .replace(/&lt;/g, '<')
        .trim();

      // 2. Generate a guaranteed globally unique ID for this specific diagram
      const uniqueId = `mermaid-canvas-${Date.now()}-${Math.floor(Math.random() * 10000)}-${i}`;

      try {
        // 3. Render directly into an isolated SVG string
        const { svg } = await mermaid.render(uniqueId, code);
        
        // 4. Inject the rendered SVG into the original container
        container.innerHTML = svg;
      } catch (error) {
        // If an explicit diagram crashes, log it and keep moving!
        console.error(`Diagram #${i + 1} failed syntax check:`, error);
        
        // Essential: Clear the internal error cache or Mermaid may lock up on the next graph
        if (mermaid.parseError) {
          try { mermaid.parseError(); } catch(_) {}
        }
        
        container.innerHTML = `<div style="color: red; padding: 10px; border: 1px dashed red;">Mermaid Syntax Error in Diagram #${i + 1}</div>`;
      }
    }
  });

