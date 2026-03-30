const mongoose = require('mongoose');
require('dotenv').config();
console.log('URI:', process.env.MONGODB_URI);
mongoose.connect(process.env.MONGODB_URI, { serverSelectionTimeoutMS: 8000 })
  .then(() => { console.log('SUCCESS: MongoDB connected'); process.exit(0); })
  .catch((err) => { console.log('ERROR:', err.message); process.exit(1); });
