import app from './app.js';

const port = Number(process.env.PORT || 4243);
app.listen(port, () => console.log('Kisaan payments test server listening on ' + port));
