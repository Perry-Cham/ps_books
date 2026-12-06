     window.onload = async function() {
            window.ViewerInstance = new DjVu.Viewer(); 

            window.ViewerInstance.render(document.getElementById('viewer'));

            try {
                await window.ViewerInstance.loadDocumentByUrl('/get_file');
                
                window.ViewerInstance.configure({
                    viewMode: 'continuous', // options: 'text', 'single', 'continuous'
                    pageNumber: 1,          // starting page
                    pageScale: 1.5          // zoom scale (~150%)
                });
            } catch (error) {
                console.error("Failed to load DjVu document:", error);
            }
        };