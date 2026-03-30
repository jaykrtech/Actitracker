const cloudinary = require('cloudinary').v2;
require('dotenv').config();
cloudinary.config({
  cloud_name: process.env.CLOUDINARY_CLOUD_NAME,
  api_key: process.env.CLOUDINARY_API_KEY,
  api_secret: process.env.CLOUDINARY_API_SECRET,
});
console.log('Cloudinary config:', cloudinary.config());
cloudinary.api.ping()
  .then(res => { console.log('Cloudinary ping SUCCESS:', res); process.exit(0); })
  .catch(err => { console.log('Cloudinary ERROR:', err.message); process.exit(1); });
